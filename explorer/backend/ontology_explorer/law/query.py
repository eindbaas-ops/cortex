"""Looking things up. Every answer names the version it came from and links to the official page."""
from __future__ import annotations

import difflib
import re
import unicodedata
from datetime import date, timedelta

from ..core import ApiError
from ..db import row, rows, scalar
from . import importer, refs, store
from .units import squash

FAR = date(9999, 12, 31)
KNOWN = "a.id, a.kind, a.number, a.label, a.heading, a.status, a.since, a.published_in, a.parts, a.body, a.refs, a.content_hash"


def resolver(c):
    def lookup(name: str) -> str | None:
        n = squash(name)
        hits = rows(c, """select id from regulation where upper(id)=upper(:n) or lower(short_title)=lower(:n) or lower(title)=lower(:n)
                          or exists (select 1 from unnest(abbreviations) x where lower(x)=lower(:n)) order by id limit 2""", n=n)
        if len(hits) > 1:
            raise ApiError(409, "ambiguous_law", f"More than one loaded law is called '{n}': {', '.join(h['id'] for h in hits)}. Use the number.")
        return hits[0]["id"] if hits else None
    return lookup


def _law(c, law: str) -> dict:
    r = row(c, "select * from regulation where id=:i", i=law)
    if not r:
        raise ApiError(404, "law_not_loaded", f"{law} is not loaded yet. Add it first.", {"law": law})
    r["name"] = r["short_title"] or r["title"]
    r["abbreviation"] = r["abbreviations"][0] if r["abbreviations"] else ""
    return r


def _brief(r: dict) -> dict:
    return {k: r[k] for k in ("id", "system", "type", "name", "abbreviation", "title", "source_url")}


def _end(d):
    return None if d is None or d == FAR else d


def _find(c, expression_id: int, number: str) -> list[dict]:
    q = f"""select {KNOWN}, x.position, coalesce(s.path,'') as section from expression_article x join article a on a.id=x.article_id
            left join section s on s.id=x.section_id where x.expression_id=:e and lower(a.number)=lower(:n) order by (a.kind<>'artikel'), x.position"""
    return rows(c, q, e=expression_id, n=number)


def _version(e: dict) -> dict:
    return {"label": e["label"], "valid_from": e["valid_from"], "valid_to": _end(e["valid_to"]), "published_until": _end(e["visible_to"]),
            "authentic": e["authentic"], "source_file": e["url"], "checksum_ok": e["verified"], "coverage": e["coverage"]}


def _pick(hits: list[dict], place: int | None) -> dict:
    return hits[(place or 1) - 1] if 0 < (place or 1) <= len(hits) else hits[0]


def _notes(law: dict, e: dict, a: dict, on: date) -> list[str]:
    out = []
    if not e["authentic"]:
        out.append("Consolidated text for information; only the versions in the Official Journal are authentic.")
    kd = law["notes"].get("key_dates")
    if kd and on.isoformat() < kd[-1]:
        out.append(f"In force since {kd[0]}, but provisions start to apply on later dates ({', '.join(kd[1:])}). Check the act's final article.")
    if a["status"] == "vervallen":
        out.append("This article was repealed.")
    if e["valid_from"] > date.today():
        out.append("This version is not in force yet.")
    return out


def article(text: str, on: str | date | None = None, known_on: str | date | None = None, place: int | None = None) -> dict:
    """One provision on one date. `known_on` answers what was published at that moment, before later retroactive changes."""
    with store.tx() as c:
        r = refs.parse(text, resolver(c))
        law = _law(c, r.law)
    if not r.article:
        raise ApiError(422, "no_article", f"Say which article of {law['name']} you want.", {"law": r.law})
    d = (on if isinstance(on, date) else refs.parse_date(on)) or r.on or date.today()
    k = known_on if isinstance(known_on, date) else refs.parse_date(known_on)
    e = importer.ensure_on(r.law, d, k)
    with store.tx() as c:
        if not e:
            first = row(c, "select min(valid_from) as a, max(valid_to) as b from expression where regulation_id=:r and valid_to>=valid_from", r=r.law)
            why = (f"The official file starts at {first['a']}; older texts are not published there." if first["a"] and d < first["a"]
                   else f"It ended on {first['b']}." if first["b"] and d > first["b"] else "The official file has no version for that day.")
            raise ApiError(404, "no_version_on_date", f"No text of {law['name']} for {d}. {why}")
        e = row(c, "select * from expression where id=:i", i=e["id"])
        hits = _find(c, e["id"], r.article)
        if not hits and r.article.lower().startswith("overweging") and law["system"] == "celex":
            # recitals stand only in the original act, not in consolidated texts
            o = row(c, "select * from expression where regulation_id=:r and authentic and loaded_at is not null", r=r.law)
            hits = _find(c, o["id"], r.article) if o else []
            e = o or e
        if not hits:
            other = row(c, """select max(e.valid_to) as last, min(e.valid_from) as first from article a join expression_article x on x.article_id=a.id
                              join expression e on e.id=x.expression_id where a.regulation_id=:r and lower(a.number)=lower(:n)""", r=r.law, n=r.article)
            hint = f" It does appear in versions between {other['first']} and {_end(other['last']) or 'now'}." if other and other["first"] else ""
            raise ApiError(404, "no_article", f"{law['name']} had no {r.article if ':' in r.article and not r.article[0].isdigit() else 'article ' + r.article} on {d}.{hint}")
        a = _pick(hits, place)
        parts = a["parts"]
        if r.part:
            want = r.part.lower()
            parts = [p for p in parts if p["ref"].lower() == want or p["ref"].lower().startswith(want + "/")]
            if not parts:
                have = list(dict.fromkeys(p["ref"] for p in a["parts"] if p["ref"]))
                raise ApiError(404, "no_part", f"{a['label']} has no part {r.part} on {d}." + (f" It has: {', '.join(have[:30])}." if have else " It is not divided into numbered parts."))
        base = refs.Ref(r.law, a["number"], r.part)
        out = {"ref": str(base), "ref_on": str(refs.Ref(r.law, a["number"], r.part, d)), "law": _brief(law), "on": d, "known_on": k,
               "kind": a["kind"], "number": a["number"], "label": a["label"], "heading": a["heading"], "section": a["section"], "status": a["status"],
               "since": a["since"], "published_in": a["published_in"], "parts": parts, "text": _text(parts), "text_hash": a["content_hash"],
               "links": a["refs"], "version": _version(e), "official_url": refs.official_url(r.law, a["number"], r.part, d, e["label"]),
               "notes": _notes(law, e, a, d),
               "decisions": scalar(c, "select count(*) from decision_ref where regulation_id=:r and lower(number)=lower(:n)", r=r.law, n=a["number"])}
        if len(hits) > 1:
            out["same_number"] = [{"place": i, "section": h["section"], "heading": h["heading"]} for i, h in enumerate(hits, 1)]
        nb = rows(c, """select x.position, a.number, a.label from expression_article x join article a on a.id=x.article_id
                        where x.expression_id=:e and x.position in (:p - 1, :p + 1)""", e=e["id"], p=a["position"])
        out["previous"] = next((n["number"] for n in nb if n["position"] < a["position"]), None)
        out["next"] = next((n["number"] for n in nb if n["position"] > a["position"]), None)
    return out


def _text(parts: list[dict]) -> str:
    return "\n".join(" | ".join(x for x in p["cells"] if x) if "cells" in p else squash(f"{p['label']} {p['text']}") for p in parts)


def history(text: str, limit: int = 60) -> dict:
    """Every wording of an article, newest first. Each article carries the date of its own wording, so only the
    versions in which it changed have to be read (and downloaded)."""
    with store.tx() as c:
        r = refs.parse(text, resolver(c))
        law = _law(c, r.law)
        ends = row(c, "select min(valid_from) as a, max(valid_from) as z from expression where regulation_id=:r and valid_to>=valid_from", r=r.law)
    if not r.article:
        raise ApiError(422, "no_article", "Give an article.")
    d, out, until = ends["z"], [], None
    for start in (ends["z"], r.on or date.today()):
        e = importer.ensure_on(r.law, start)
        with store.tx() as c:
            if e and _find(c, e["id"], r.article):
                d = start
                break
    else:
        raise ApiError(404, "no_article", f"{law['name']} has no article {r.article} now or on {r.on or date.today()}.")
    gone = d != ends["z"]
    complete = False
    while len(out) < limit:
        e = importer.ensure_on(r.law, d)
        if not e:
            complete = True
            break
        with store.tx() as c:
            hits = _find(c, e["id"], r.article)
        if not hits:
            complete = True
            break
        a = hits[0]
        frm = max(ends["a"], min(a["since"] or e["valid_from"], e["valid_from"])) if a["since"] else e["valid_from"]
        w = {"from": a["since"] if a["since"] and a["since"] < ends["a"] else frm, "to": until, "published_in": a["published_in"], "status": a["status"], "heading": a["heading"],
             "text": a["body"], "version": e["label"], "hash": a["content_hash"]}
        if out and out[-1]["text"] == w["text"] and out[-1]["heading"] == w["heading"] and out[-1]["status"] == w["status"]:
            out[-1]["from"], out[-1]["published_in"] = w["from"], w["published_in"] or out[-1]["published_in"]
        else:
            out.append(w)
        d = frm - timedelta(days=1)
        until = d
        if d < ends["a"]:
            complete = True
            break
    if gone and out and out[0]["to"] is None:
        out[0]["to_unknown"] = True
    return {"ref": str(refs.Ref(r.law, r.article)), "law": _brief(law), "wordings": out, "complete": complete,
            "source_starts": ends["a"], "note": "" if complete else f"Only the {limit} most recent wordings are shown."}


def diff(text: str, a: str, b: str) -> dict:
    """What changed between two dates, word by word."""
    x, y = article(text, on=a), article(text, on=b)
    ta, tb = (re.findall(r"\s+|[^\s]+", t["text"]) for t in (x, y))
    seg = []
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, ta, tb, autojunk=False).get_opcodes():
        if op == "equal":
            seg.append(["same", "".join(ta[i1:i2])])
        else:
            if i2 > i1:
                seg.append(["old", "".join(ta[i1:i2])])
            if j2 > j1:
                seg.append(["new", "".join(tb[j1:j2])])
    keep = ("on", "since", "published_in", "version", "official_url", "status")
    return {"ref": x["ref"], "changed": x["text"] != y["text"], "segments": seg, "before": {k: x[k] for k in keep}, "after": {k: y[k] for k in keep}}


def contents(law: str, on: str | None = None) -> dict:
    d = refs.parse_date(on) or date.today()
    with store.tx() as c:
        r = _law(c, (resolver(c)(law) or law))
    e = importer.ensure_on(r["id"], d)
    if not e:
        raise ApiError(404, "no_version_on_date", f"No text of {r['name']} for {d}.")
    with store.tx() as c:
        e = row(c, "select * from expression where id=:i", i=e["id"])
        items = rows(c, """select a.kind, a.number, a.label, a.heading, a.status, a.since, coalesce(s.path,'') as section, left(a.body, 90) as start
                           from expression_article x join article a on a.id=x.article_id left join section s on s.id=x.section_id
                           where x.expression_id=:e order by x.position""", e=e["id"])
        n = rows(c, "select count(*) as known, count(loaded_at) as loaded, min(valid_from) as first from expression where regulation_id=:r", r=r["id"])[0]
        return {"law": _brief(r) | {"authority": r["authority"], "areas": r["areas"], "notes": r["notes"], "checked_at": r["checked_at"]},
                "on": d, "version": _version(e), "versions": n, "items": items}


def search(q: str, on: str | None = None, law: str | None = None, limit: int = 30) -> dict:
    """Full text over the versions that applied on a date and are loaded, laws and decisions apart."""
    q = squash(q)[:300]
    d = refs.parse_date(on) or date.today()
    if not q:
        return {"query": q, "on": d, "direct": None, "articles": [], "decisions": []}
    direct = None
    if re.search(r"\d", q):
        try:
            a = article(q, on=d)
            direct = {"ref": a["ref"], "law": a["law"], "label": a["label"], "heading": a["heading"]}
        except ApiError:
            pass
    with store.tx() as c:
        lid = resolver(c)(law) or law if law else None
        ts = "websearch_to_tsquery('dutch', :q)"
        if not scalar(c, f"select numnode({ts}) > 0", q=q):
            return {"query": q, "on": d, "direct": direct, "articles": [], "decisions": []}

        def run(tq, qv):
            return rows(c, f"""with hit as (select a.id, a.regulation_id, a.kind, a.number, a.label, a.heading, a.since, a.body, a.status,
                                 ts_rank_cd(a.tsv, {tq}, 1) * case when a.kind='artikel' then 1 else 0.4 end as score from article a
                               where a.tsv @@ {tq} and (cast(:l as text) is null or a.regulation_id=:l)
                                 and exists (select 1 from expression_article x join expression e on e.id=x.expression_id where x.article_id=a.id
                                 and :d between e.valid_from and e.valid_to and :k between e.visible_from and e.visible_to)
                               order by score desc, a.id limit :n)
                             select h.regulation_id, h.kind, h.number, h.label, h.heading, h.since, h.status, h.score, r.short_title, r.title, r.abbreviations,
                               ts_headline('dutch', left(h.body, 20000), {tq}, 'StartSel=[[, StopSel=]], MaxWords=36, MinWords=18, MaxFragments=1') as snippet
                             from hit h join regulation r on r.id=h.regulation_id order by h.score desc, h.id""", q=qv, l=lid, d=d, k=date.today(), n=limit)
        arts, widened = run(ts, q), False
        words = [w for w in re.findall(r"\w+", q) if len(w) > 2]
        # Dutch writes compounds as one word, so also match words that begin with these; then any of the words
        for glue in (" & ", " | "):
            if len(arts) >= 5 or not words or '"' in q:
                break
            have = {(a["regulation_id"], a["number"], a["kind"]) for a in arts}
            more = [a for a in run("to_tsquery('dutch', :q)", glue.join(w + ":*" for w in words)) if (a["regulation_id"], a["number"], a["kind"]) not in have]
            arts, widened = (arts + more)[:limit], widened or bool(more)
        dec = [] if lid else rows(c, f"""select d.ecli, d.court, d.decided, d.case_number, d.title,
                 ts_headline('dutch', left(case when d.summary<>'' then d.summary else d.body end, 20000), {ts}, 'StartSel=[[, StopSel=]], MaxWords=36, MinWords=18, MaxFragments=1') as snippet
                 from decision d where d.tsv @@ {ts} order by ts_rank_cd(d.tsv, {ts}, 1) desc, d.decided desc limit 15""", q=q)
    return {"query": q, "on": d, "direct": direct, "widened": widened and bool(arts), "decisions": dec,
            "articles": [{"ref": str(refs.Ref(a["regulation_id"], a["number"])), "law": a["short_title"] or a["title"],
                          "abbreviation": a["abbreviations"][0] if a["abbreviations"] else "", **{k: a[k] for k in
                          ("kind", "label", "heading", "since", "status", "snippet")}} for a in arts]}


def decisions(text: str, limit: int = 50) -> dict:
    with store.tx() as c:
        r = refs.parse(text, resolver(c))
        q = """from decision_ref f join decision d on d.ecli=f.ecli where f.regulation_id=:l and (:n='' or lower(f.number)=lower(:n))"""
        return {"ref": str(refs.Ref(r.law, r.article)), "total": scalar(c, f"select count(distinct d.ecli) {q}", l=r.law, n=r.article),
                "decisions": rows(c, f"""select distinct on (d.decided, d.ecli) d.ecli, d.court, d.decided, d.case_number, left(d.summary, 600) as summary, d.url, f.origin, f.quote
                                         {q} order by d.decided desc, d.ecli limit :m""", l=r.law, n=r.article, m=limit),
                "note": "Only decisions loaded here. 'text' means the citation was recognised in the text, not listed by the court."}


def decision(ecli: str) -> dict:
    with store.tx() as c:
        d = row(c, """select ecli, title, court, decided, published, case_number, procedure, areas, summary, body, url from decision where ecli=:e""", e=ecli.strip().upper())
        if not d:
            raise ApiError(404, "not_found", f"{ecli} is not loaded.")
        d["cites"] = rows(c, """select f.regulation_id as law, f.number, f.origin, f.quote, coalesce(nullif(r.short_title,''), r.title) as name, r.abbreviations
                                from decision_ref f left join regulation r on r.id=f.regulation_id where f.ecli=:e order by f.regulation_id, f.number""", e=d["ecli"])
        return d


def _plain(s: str) -> str:
    s = unicodedata.normalize("NFKD", squash(s).lower())  # één and een, coördinatie and coordinatie read the same
    return re.sub(r"[^\w€%]+", " ", "".join(ch for ch in s if not unicodedata.combining(ch))).strip()


def check(items: list[dict]) -> dict:
    """For steps, rules and letters that lean on the law: does each one still stand?

    item: {ref, quote?, checked_on?}. A quote must appear word for word in the article as it stands today.
    """
    out = []
    for it in items[:500]:
        raw = str(it.get("ref") or "")
        res = {"ref": raw, "status": "ok", "message": ""}
        try:
            now = article(raw.split("@")[0], on=date.today())
            res |= {"resolved": now["ref"], "since": now["since"], "official_url": now["official_url"], "text_hash": now["text_hash"]}
            quote, then = str(it.get("quote") or ""), refs.parse_date(it.get("checked_on"))
            if now["status"] == "vervallen":
                res |= {"status": "repealed", "message": "This article was repealed."}
            elif quote and f" {_plain(quote)} " not in f" {_plain(now['text'])} ":
                res |= {"status": "quote_missing", "message": "The quoted words are not in the current text."}
            elif then:
                old = article(raw.split("@")[0], on=then)
                if old["text"] != now["text"]:
                    res |= {"status": "changed", "message": f"The text changed after {then}. Read it again."}
        except ApiError as e:
            res |= {"status": "not_found" if e.status == 404 else "error", "message": e.message, "code": e.code}
        out.append(res)
    return {"on": date.today(), "checked": len(out), "attention": sum(r["status"] != "ok" for r in out), "results": out}


def laws(q: str = "", limit: int = 200) -> list[dict]:
    with store.tx() as c:
        return rows(c, """select r.id, r.system, r.type, coalesce(nullif(r.short_title,''), r.title) as name, r.title, r.abbreviations, r.checked_at,
                            (select count(*) from expression e where e.regulation_id=r.id) as versions,
                            (select count(*) from expression e where e.regulation_id=r.id and e.loaded_at is not null) as loaded
                          from regulation r where :q='' or r.title ilike '%'||:q||'%' or r.short_title ilike '%'||:q||'%'
                            or r.id=upper(:q) or exists (select 1 from unnest(r.abbreviations) x where lower(x)=lower(:q))
                          order by (r.abbreviations='{}'), name limit :n""", q=q.strip(), n=limit)


def status() -> dict:
    with store.tx() as c:
        n = row(c, """select (select count(*) from regulation where system='bwb') as dutch_laws, (select count(*) from regulation where system='celex') as eu_acts,
                        (select count(*) from expression) as versions_known, (select count(*) from expression where loaded_at is not null) as versions_loaded,
                        (select count(*) from article) as wordings, (select count(*) from decision) as decisions, (select count(*) from decision_ref) as citations,
                        (select max(checked_at) from regulation) as last_checked, (select value from law_meta where key='synced_at') as synced_at,
                        (select min(coverage) from expression where loaded_at is not null) as lowest_coverage,
                        pg_database_size(current_database()) as bytes""")
        return n | {"sources": [
            {"name": "Basiswettenbestand", "what": "Dutch laws and regulations", "licence": "CC0 1.0", "url": "https://data.overheid.nl/dataset/basis-wetten-bestand"},
            {"name": "Cellar", "what": "EU law", "licence": "Reuse with source named", "url": "https://op.europa.eu/en/web/cellar"},
            {"name": "Rechtspraak Open Data", "what": "Court decisions", "licence": "Public domain; at most 10 calls a second, no bulk copy", "url": "https://www.rechtspraak.nl/Uitspraken/Paginas/Open-Data.aspx"}]}
