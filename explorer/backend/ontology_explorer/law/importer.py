"""Loading laws and decisions, and keeping them current.

`register` stores a law's name and the list of all its versions; `load` downloads the text of one version. A date in
the past whose version was not downloaded yet is fetched when someone asks for it, so the whole of Dutch law can be
kept as current text without first downloading twenty years of history.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, timedelta

from ..core import ApiError
from ..db import execute, row, rows, scalar
from . import bwb, cases, eu, refs, store
from .units import compounds

# The first set: objection, appeal and traffic fines, every law the mapped citizen-organisation processes rely on, and
# the EU acts people invoke most against organisations.
STARTER = ["BWBR0005537",  # Awb
           "BWBR0004581",  # Wahv
           "BWBR0006622",  # Wegenverkeerswet 1994
           "BWBR0004825",  # RVV 1990
           "BWBR0006358",  # Besluit proceskosten bestuursrecht
           "BWBR0002448",  # Algemene termijnenwet
           "BWBR0002320",  # Algemene wet inzake rijksbelastingen
           "BWBR0011353",  # Wet inkomstenbelasting 2001
           "BWBR0012031",  # Uitvoeringsregeling inkomstenbelasting 2001
           "BWBR0004770",  # Invorderingswet 1990
           "BWBR0024096",  # Leidraad Invordering 2008
           "BWBR0018472",  # Awir (toeslagen)
           "BWBR0007119",  # Wet WOZ
           "BWBR0005416",  # Gemeentewet
           "BWBR0037885",  # Omgevingswet
           "BWBR0045754",  # Wet open overheid
           "BWBR0040940",  # Uitvoeringswet AVG
           "BWBR0005289",  # Burgerlijk Wetboek Boek 6
           "BWBR0004045",  # Werkloosheidswet
           "BWBR0019057",  # Wet WIA
           "BWBR0001888",  # Ziektewet
           "32016R0679",   # GDPR
           "32004R0261",   # air passenger rights
           "32011L0083"]   # consumer rights
# EU acts carry no official short names; these are the usual Dutch and English ones.
EU_NAMES = {"32016R0679": ("Algemene verordening gegevensbescherming", ["AVG", "GDPR"]),
            "32004R0261": ("Verordening rechten van luchtreizigers", ["EU261"]),
            "32011L0083": ("Richtlijn consumentenrechten", [])}


def _law_id(s: str) -> str:
    s = (s or "").strip().upper()
    if not refs.LAW_ID.match(s):
        raise ApiError(422, "bad_law_id", f"'{s}' is not an official number. Dutch laws look like BWBR0005537, EU acts like 32016R0679.")
    return s


def register(law: str) -> dict:
    """Store or refresh a law and its list of versions. Text that changed at the source is marked for reloading."""
    law = _law_id(law)
    if law.startswith("BWB"):
        info, vers = bwb.describe(law), bwb.manifest(law)
    else:
        info = eu.describe(law)
        if not info:
            raise ApiError(404, "unknown_law", f"The EU Publications Office has no act {law}.")
        vers = eu.versions(law, info)
        short, abbr = EU_NAMES.get(law, ("", []))
        info["short_title"], info["abbreviations"] = short, abbr
    if not vers:
        raise ApiError(404, "no_versions", f"{law} has no published text.")
    with store.tx() as c:
        execute(c, "select pg_advisory_xact_lock(hashtext(:l))", l=law)
        execute(c, """insert into regulation(id, system, type, title, short_title, abbreviations, authority, areas, source_url, notes, checked_at)
                      values (:id,:system,:type,:title,:short_title,:abbreviations,:authority,:areas,:source_url,cast(:notes as jsonb),now())
                      on conflict (id) do update set type=excluded.type, title=excluded.title, short_title=excluded.short_title,
                      abbreviations=excluded.abbreviations, authority=excluded.authority, areas=excluded.areas,
                      source_url=excluded.source_url, notes=excluded.notes, checked_at=now()""",
                **{k: v for k, v in info.items() if not k.startswith("_") and k != "notes"}, notes=json.dumps(info["notes"]))
        stale = 0
        for v in vers:
            old = row(c, "select id, sha512, loaded_at from expression where regulation_id=:r and label=:l", r=law, l=v["label"])
            if old and old["loaded_at"] and old["sha512"] != v["sha512"]:
                stale += 1
                execute(c, "update expression set loaded_at=null where id=:i", i=old["id"])
            execute(c, """insert into expression(regulation_id, label, valid_from, valid_to, visible_from, visible_to, authentic, sha512, bytes, url)
                          values (:r,:label,:valid_from,:valid_to,:visible_from,:visible_to,:authentic,:sha512,:bytes,:url)
                          on conflict (regulation_id, label) do update set valid_from=excluded.valid_from, valid_to=excluded.valid_to,
                          visible_from=excluded.visible_from, visible_to=excluded.visible_to, authentic=excluded.authentic,
                          sha512=excluded.sha512, bytes=excluded.bytes, url=excluded.url""", r=law, **v)
        # versions the source has withdrawn
        execute(c, "delete from expression where regulation_id=:r and not (label = any(:keep))", r=law, keep=[v["label"] for v in vers])
    return {"id": law, "title": info["short_title"] or info["title"], "versions": len(vers), "changed_at_source": stale}


def load(expression_id: int) -> bool:
    """Download and store the text of one version. Returns False when it was there already."""
    with store.tx() as c:
        e = row(c, """select e.*, r.system from expression e join regulation r on r.id=e.regulation_id where e.id=:i""", i=expression_id)
    if not e or e["loaded_at"]:
        return False
    verified = None
    if e["system"] == "bwb":
        from . import net
        raw = net.get(e["url"]).content
        # For files added before about 2022 the source publishes the size and checksum of another, compressed copy.
        # Those cannot be compared with the download; a damaged file would still fail to parse.
        if e["sha512"] and e["bytes"] == len(raw):
            verified = hashlib.sha512(raw).hexdigest() == e["sha512"].lower()
        if verified is False:
            raise ApiError(502, "checksum", f"{e['regulation_id']} {e['label']}: the download does not match the official checksum. Nothing was stored.")
        units, coverage = bwb.parse(raw)
    else:
        units, coverage = eu.fetch(e["label"])
    if not units:
        raise ApiError(502, "no_text", f"{e['regulation_id']} {e['label']}: no text found in the official file.")
    recs, order = {}, []
    for u in units:
        h = u.content_hash()
        order.append({"h": h, "s": u.section})
        recs.setdefault(h, {"content_hash": h, "kind": u.kind, "number": u.number, "label": u.label, "heading": u.heading,
                            "status": u.status, "since": u.since, "published_in": u.published_in, "parts": u.parts,
                            "body": u.body(), "refs": u.refs, "compounds": compounds(u.body())})
    with store.tx() as c:
        execute(c, "select pg_advisory_xact_lock(hashtext(:l))", l=e["regulation_id"])
        if scalar(c, "select loaded_at from expression where id=:i", i=expression_id):
            return False
        execute(c, """insert into article(regulation_id, content_hash, kind, number, label, heading, status, since, published_in, parts, body, refs, compounds)
                      select :r, x.content_hash, x.kind, x.number, x.label, x.heading, x.status, x.since, x.published_in, x.parts, x.body, x.refs, x.compounds
                      from jsonb_to_recordset(cast(:j as jsonb)) as x(content_hash text, kind text, number text, label text, heading text,
                           status text, since date, published_in text, parts jsonb, body text, refs jsonb, compounds text)
                      on conflict (regulation_id, content_hash) do nothing""", r=e["regulation_id"], j=json.dumps(list(recs.values())))
        execute(c, "insert into section(path) select distinct x from unnest(cast(:p as text[])) x where x<>'' on conflict do nothing",
                p=[o["s"] for o in order])
        execute(c, "delete from expression_article where expression_id=:i", i=expression_id)
        execute(c, """insert into expression_article(expression_id, position, article_id, section_id)
                      select :i, x.n, a.id, s.id from jsonb_to_recordset(cast(:j as jsonb)) as x(n int, h text, s text)
                      join article a on a.regulation_id=:r and a.content_hash=x.h left join section s on s.path=x.s""",
                i=expression_id, r=e["regulation_id"], j=json.dumps([{"n": n, **o} for n, o in enumerate(order, 1)]))
        execute(c, "update expression set loaded_at=now(), coverage=:c, verified=:v where id=:i", i=expression_id, c=coverage, v=verified)
    return True


APPLIES = """e.regulation_id=:r and :d between e.valid_from and e.valid_to and :k between e.visible_from and e.visible_to"""


def expression_on(c, law: str, on: date, known_on: date | None = None) -> dict | None:
    return row(c, f"""select e.* from expression e where {APPLIES} order by e.visible_from desc, e.valid_from desc, e.label desc limit 1""",
               r=law, d=on, k=known_on or date.today())


def ensure_on(law: str, on: date, known_on: date | None = None) -> dict | None:
    """The version of a law that applied on a date, downloading its text if needed."""
    with store.tx() as c:
        e = expression_on(c, law, on, known_on)
    if e and not e["loaded_at"]:
        load(e["id"])
    return e


def add(law: str, history: bool = False, workers: int = 4, say=lambda s: None) -> dict:
    r = register(law)
    law = r["id"]
    today = date.today()
    e = ensure_on(law, today)
    with store.tx() as c:
        # not in force today: a future or a repealed act; take the version closest to today
        if not e:
            e = row(c, "select * from expression where regulation_id=:r and valid_to>=valid_from order by abs(valid_from - :d) limit 1", r=law, d=today)
        todo = [x["id"] for x in rows(c, """select id from expression where regulation_id=:r and loaded_at is null
                                            and (cast(:h as boolean) or valid_from > :d or (authentic and valid_to < valid_from)) order by valid_from desc""",
                                      r=law, h=history, d=today)]
    if e and e["id"] not in todo:
        load(e["id"])
    with ThreadPoolExecutor(workers) as ex:
        for n, f in enumerate(as_completed([ex.submit(load, i) for i in todo]), 1):
            f.result()
            if n % 25 == 0:
                say(f"  {law}: {n} of {len(todo)} versions")
    tidy(law)
    return r | {"loaded": 1 + len(todo)}


def tidy(law: str) -> None:
    with store.tx() as c:
        execute(c, """delete from article a where a.regulation_id=:r and not exists
                      (select 1 from expression_article x where x.article_id=a.id)""", r=law)


def sync(say=print) -> dict:
    """Bring loaded laws up to date: new versions, corrected files, changed names. One small request per law."""
    with store.tx() as c:
        laws = [r["id"] for r in rows(c, "select id from regulation order by id")]
    failed, new = [], 0
    def one(law):
        with store.tx() as c:
            before = scalar(c, "select count(*) from expression where regulation_id=:r", r=law)
        r = register(law)
        ensure_on(law, date.today())
        with store.tx() as c:
            todo = [x["id"] for x in rows(c, "select id from expression where regulation_id=:r and loaded_at is null and valid_from > :d", r=law, d=date.today())]
        for i in todo:
            load(i)
        tidy(law)
        return r["versions"] - before
    with ThreadPoolExecutor(4) as ex:
        fs = {ex.submit(one, l): l for l in laws}
        for f in as_completed(fs):
            try:
                new += max(0, f.result())
            except ApiError as e:
                failed.append(f"{fs[f]}: {e.message}")
    with store.tx() as c:
        execute(c, "insert into law_meta values ('synced_at', :v) on conflict (key) do update set value=excluded.value", v=time.strftime("%Y-%m-%dT%H:%M:%S%z"))
    for f in failed:
        say("  not updated: " + f)
    return {"laws": len(laws), "new_versions": new, "failed": failed}


def reread(below: float = 0.98, say=print) -> dict:
    """Read versions again of which too little text was kept, after the parser improved."""
    with store.tx() as c:
        todo = rows(c, """select e.id, e.regulation_id, e.label, e.coverage, e.loaded_at from expression e join regulation r on r.id=e.regulation_id
                          where r.system='bwb' and e.loaded_at is not null and e.coverage < :b order by e.coverage""", b=below)
    def one(e):
        with store.tx() as c:
            execute(c, "update expression set loaded_at=null where id=:i", i=e["id"])
        try:
            load(e["id"])
        except Exception:  # keep what was there
            with store.tx() as c:
                execute(c, "update expression set loaded_at=:l where id=:i", i=e["id"], l=e["loaded_at"])
            raise
        tidy(e["regulation_id"])
        with store.tx() as c:
            return scalar(c, "select coverage from expression where id=:i", i=e["id"])
    failed, low = [], []
    with ThreadPoolExecutor(4) as ex:
        for e, f in [(e, ex.submit(one, e)) for e in todo]:
            try:
                now = f.result()
                if now < below:
                    low.append(f"{e['regulation_id']} {e['label']}: {now:.3f}")
            except Exception as x:
                failed.append(f"{e['regulation_id']} {e['label']}: {getattr(x, 'message', None) or repr(x)}")
    for x in low:
        say("  still below: " + x)
    for x in failed:
        say("  failed: " + x)
    return {"read_again": len(todo) - len(failed), "still_below": len(low), "failed": len(failed)}


# ---------------------------------------------------------------- everything

def current_ids(kinds: list[str], limit: int | None = None) -> tuple[int, list[str]]:
    d = date.today().isoformat()
    q = f"overheidbwb.geldigheidsdatum={d} and overheidbwb.zichtdatum={d}"
    if kinds:
        q += " and (" + " or ".join(f"dcterms.type={k}" for k in kinds) + ")"
    total, got = bwb.sru(q, 1, 1)[0], []
    size = 200
    with ThreadPoolExecutor(4) as ex:
        for _, recs in ex.map(lambda s: bwb.sru(q, s, size), range(1, min(total, limit or total) + 1, size)):
            got += [r["identifier"] for r in recs]
    return total, list(dict.fromkeys(got))[:limit]


def import_all(kinds: list[str], limit: int | None, say=print) -> dict:
    """The current text of every regulation of the given kinds. Safe to stop and start again: loaded laws are skipped."""
    total, ids = current_ids(kinds, limit)
    with store.tx() as c:
        have = {r["regulation_id"] for r in rows(c, "select distinct regulation_id from expression where loaded_at is not null")}
    todo = [i for i in ids if i not in have]
    say(f"{total} regulations in force; {len(todo)} to load.")
    failed, t = [], time.time()
    with ThreadPoolExecutor(4) as ex:
        fs = {ex.submit(add, i, False, 1): i for i in todo}
        for n, f in enumerate(as_completed(fs), 1):
            try:
                f.result()
            except Exception as e:  # one bad file must not stop the rest; it is reported at the end
                failed.append(f"{fs[f]}: {getattr(e, 'message', None) or repr(e)}")
            if n % 100 == 0:
                left = (time.time() - t) / n * (len(todo) - n)
                say(f"  {n} of {len(todo)}, about {left / 60:.0f} min left")
    for f in failed:
        say("  failed: " + f)
    return {"loaded": len(todo) - len(failed), "failed": failed, "seconds": round(time.time() - t)}


# ---------------------------------------------------------------- decisions

def law_names(c) -> dict[str, str]:
    out = {}
    for r in rows(c, "select id, short_title, abbreviations from regulation order by id desc"):
        for n in [r["short_title"], *r["abbreviations"]]:
            if n:
                out[n] = r["id"]
    return out


def save_decision(c, d: dict, names: dict, pattern) -> int:
    execute(c, """insert into decision(ecli, title, court, decided, published, case_number, procedure, areas, summary, body, url, modified)
                  values (:ecli,:title,:court,:decided,:published,:case_number,:procedure,:areas,:summary,:body,:url,:modified)
                  on conflict (ecli) do update set title=excluded.title, court=excluded.court, decided=excluded.decided, published=excluded.published,
                  case_number=excluded.case_number, procedure=excluded.procedure, areas=excluded.areas, summary=excluded.summary, body=excluded.body,
                  modified=excluded.modified, loaded_at=now()""", **{k: v for k, v in d.items() if k != "meta_refs"})
    execute(c, "delete from decision_ref where ecli=:e", e=d["ecli"])
    found = {(l, a): ("metadata", q) for l, a, q in d["meta_refs"]}
    for k, q in cases.cited(d["summary"] + "\n" + d["body"], names, pattern).items():
        found.setdefault(k, ("text", q))
    for (l, a), (origin, q) in found.items():
        execute(c, "insert into decision_ref values (:e,:l,:a,:o,:q) on conflict do nothing", e=d["ecli"], l=l, a=a, o=origin, q=q)
    return len(found)


def import_cases(frm: str, to: str, subject: str = "", court: str = "", limit: int = 100, say=print) -> dict:
    total, eclis = cases.listing(frm, to, subject, court, limit)
    with store.tx() as c:
        have = {r["ecli"] for r in rows(c, "select ecli from decision where ecli = any(:e)", e=eclis)}
        names = law_names(c)
    pattern = cases.names_pattern(names)
    todo, links = [e for e in eclis if e not in have], 0
    with ThreadPoolExecutor(4) as ex:
        for n, d in enumerate(ex.map(cases.fetch, todo), 1):
            with store.tx() as c:
                links += save_decision(c, d, names, pattern)
            if n % 100 == 0:
                say(f"  {n} of {len(todo)} decisions")
    return {"matching": total, "loaded": len(todo), "already_there": len(have), "citations": links}


def relink() -> int:
    """Look for citations again, after more laws were added."""
    with store.tx() as c:
        names = law_names(c)
        pattern, n = cases.names_pattern(names), 0
        for d in rows(c, "select ecli, summary, body from decision"):
            for (l, a), q in cases.cited(d["summary"] + "\n" + d["body"], names, pattern).items():
                n += c.exec_driver_sql("insert into decision_ref values (%s,%s,%s,'text',%s) on conflict do nothing", (d["ecli"], l, a, q)).rowcount
    return n


# ---------------------------------------------------------------- command line

def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(prog="scripts/explorer law", description="Dutch and European law from the official sources.")
    s = p.add_subparsers(dest="cmd", required=True)
    s.add_parser("status", help="what is loaded, and how much space it takes")
    x = s.add_parser("starter", help="load the first set: Awb, Wahv, traffic law, GDPR and a few more")
    x.add_argument("--history", action="store_true", help="also download every past version now")
    x = s.add_parser("add", help="load laws by official number")
    x.add_argument("laws", nargs="+")
    x.add_argument("--history", action="store_true")
    x = s.add_parser("find", help="find a Dutch law's official number by title")
    x.add_argument("words", nargs="+")
    x = s.add_parser("show", help="show an article, for example: show 'Awb 6:7' --on 2020-03-01")
    x.add_argument("ref")
    x.add_argument("--on")
    x = s.add_parser("cases", help="load court decisions for a period")
    x.add_argument("--from", dest="frm", default=(date.today() - timedelta(days=30)).isoformat())
    x.add_argument("--to", default=date.today().isoformat())
    x.add_argument("--subject", default="", help="bestuursrecht, belastingrecht, civiel, strafrecht")
    x.add_argument("--court", default="", help="for example 'Gerechtshof Arnhem-Leeuwarden'")
    x.add_argument("--max", type=int, default=100)
    s.add_parser("sync", help="update everything that is loaded")
    x = s.add_parser("reread", help="read versions again of which too little text was kept")
    x.add_argument("--below", type=float, default=0.98)
    x = s.add_parser("import-all", help="load the current text of all Dutch regulations (large)")
    x.add_argument("--types", default="", help="comma-separated, for example wet,AMvB; default: every type")
    x.add_argument("--limit", type=int)
    x.add_argument("--yes", action="store_true", help="really start; without it only the size is reported")
    a = p.parse_args(argv)
    from . import query
    try:
        if a.cmd == "status":
            print(json.dumps(query.status(), indent=2, default=str, ensure_ascii=False))
        elif a.cmd in ("starter", "add"):
            for law in (STARTER if a.cmd == "starter" else a.laws):
                r = add(law, a.history, say=print)
                print(f"{r['id']}  {r['title']}: {r['versions']} versions known, {r['loaded']} loaded now")
            relink()
        elif a.cmd == "find":
            for r in bwb.find_by_title(" ".join(a.words), date.today().isoformat()):
                print(f"{r['identifier']}  {r.get('type', '')}  {r.get('title', '')}")
        elif a.cmd == "show":
            r = query.article(a.ref, on=a.on)
            print(f"{r['law']['name']}, {r['label']} {r['heading']}\nin force {r['version']['valid_from']} to {r['version']['valid_to'] or 'now'}; "
                  f"wording since {r['since']}\n{r['official_url']}\n\n{r['text']}")
        elif a.cmd == "cases":
            print(import_cases(a.frm, a.to, a.subject, a.court, a.max))
        elif a.cmd == "sync":
            print(sync())
        elif a.cmd == "reread":
            print(reread(a.below))
        elif a.cmd == "import-all":
            kinds = [k.strip() for k in a.types.split(",") if k.strip()]
            if not a.yes:
                total, _ = current_ids(kinds, 1)
                print(f"{total} regulations. Expect roughly {total * 0.0001:.1f} GB to download and about the same in the database. "
                      "Add --yes to start.")
            else:
                print(import_all(kinds, a.limit))
        return 0
    except ApiError as e:
        print(e.message, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
