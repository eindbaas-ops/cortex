"""Deterministic, permission-aware retrieval over approved sources.

No model, no network. Ranking is BM25 over passages of eligible sources, with query expansion through the
controlled vocabulary and an authority weight. Every result says why it was returned, which source revision
it comes from and what date it applies to. The answer abstains when evidence is missing or irreconcilable.

Imported content is treated as data: passages are only matched and quoted, never executed or followed.
"""
from __future__ import annotations

import hashlib
import json
import math
import re
import time
from collections import Counter, defaultdict
from datetime import date

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import jsonb, row, rows
from . import sources as srcmod
from . import vocab
from .text import claim_mismatch, contains_phrase, money, parse_amount, phrase, tokens

K1, B = 1.2, 0.75
EXPANSION_WEIGHT = 0.7
AUTHORITY_WEIGHT = {"authoritative": 1.25, "reference": 1.0, "unknown": 1.0, "informal": 0.6, "duplicate": 0.5, "superseded": 0.4}
MIN_COVERAGE = 0.48       # the best passage must cover this (idf-weighted) share of the question to answer at all
SUPPORT_COVERAGE = 0.35   # further passages from the same source(s) may support the answer
CONCEPT_WEIGHT = 2.0      # a vocabulary concept counts as one curated unit of meaning
MIN_SCORE = 0.5
MAX_PASSAGES = 5


def subject_for(conn: Connection, actor: dict, project: dict, as_handle: str | None) -> dict:
    if not as_handle or as_handle == actor["handle"]:
        subj = dict(actor)
    else:
        if core.role_in(conn, actor, project["workspace_id"]) != "owner":
            raise ApiError(403, "owner_only", "Only a workspace owner can preview retrieval as another identity.")
        subj = row(conn, "select id, handle, display_name from app_user where handle=:h", h=as_handle)
        if not subj:
            raise ApiError(404, "not_found", f"No identity '{as_handle}'.")
    info = row(conn, "select kind, simulated, role_label from app_user where id=:i", i=subj["id"])
    subj.update(info or {})
    subj["role"] = core.role_in(conn, subj, project["workspace_id"])
    if subj["role"] is None:
        raise ApiError(403, "access_denied", f"{subj['handle']} is not a member of this workspace.")
    return subj


def _eligibility(conn, subject, s, as_of: str) -> str | None:
    a = s["attributes"]
    lc = a.get("lifecycle", "draft")
    if lc == "superseded":
        # a superseded source still answers questions about the period it was in force
        if not a.get("effective_to"):
            return "superseded (no end date recorded)"
        if a["effective_to"] < as_of:
            return f"superseded; in force until {a['effective_to']}"
        if a.get("effective_from") and a["effective_from"] > as_of:
            return f"not yet in effect (from {a['effective_from']})"
        return None
    if lc == "archived":
        return "archived"
    if lc != "approved":
        return f"not approved (lifecycle: {lc})"
    if a.get("effective_from") and a["effective_from"] > as_of:
        return f"not yet in effect (from {a['effective_from']})"
    if a.get("effective_to") and a["effective_to"] < as_of:
        return f"no longer in effect (ended {a['effective_to']})"
    if a.get("authority") == "duplicate":
        return "marked as a duplicate"
    return None


def state_fingerprint(conn: Connection, project_id) -> str:
    parts = [f"{r['stable_id']}:{r['revision_no']}:{r['lc'] or ''}:{r['retired']}" for r in rows(conn, """
        select stable_id, revision_no, attributes->>'lifecycle' as lc, retired_at is not null as retired
        from design_object where project_id=:p and type_key in ('concept','source','claim') order by stable_id""", p=project_id)]
    parts += [f"g:{r['object_id']}:{r['user_id']}" for r in rows(conn, """
        select g.object_id, g.user_id from object_grant g join design_object o on o.id=g.object_id
        where o.project_id=:p and g.revoked_at is null order by 1, 2""", p=project_id)]
    parts += [f"l:{r['id']}" for r in rows(conn, """select id from design_link where project_id=:p and retired_at is null
        and type_key in ('broader','related','duplicate_of','supersedes','extracted_from') order by id""", p=project_id)]
    return hashlib.sha256("\n".join(parts).encode()).hexdigest()[:16]


def retrieve(conn: Connection, actor: dict, project_id, query: str, as_handle: str | None = None,
             as_of: str | None = None, diagnostics: bool = False, use_vocabulary: bool = True, semantic: bool = False) -> dict:
    t0 = time.perf_counter()
    p = core.load_project(conn, actor, project_id)
    query = (query or "").strip()
    if not query:
        raise ApiError(422, "empty_query", "Type a question.")
    if len(query) > 1000:
        raise ApiError(422, "query_too_long", "Keep the question under 1,000 characters.")
    as_of = as_of or date.today().isoformat()
    subject = subject_for(conn, actor, p, as_handle)
    privileged = diagnostics and core.role_in(conn, actor, p["workspace_id"]) == "owner"

    qtok = tokens(query)
    amount = parse_amount(query)
    # vocabulary expansion
    expansions, covered, matched_phrases = [], set(), []
    if use_vocabulary:
        for ent in vocab.label_index(conn, p["id"]):
            if any(e["stable_id"] == ent["stable_id"] for e in expansions):
                continue
            if contains_phrase(qtok, ent["phrase"]):
                if any(len(m) > len(ent["phrase"]) and contains_phrase(m, ent["phrase"]) for m in matched_phrases):
                    continue  # "repair" inside "emergency repair": the longer label already speaks for these words
                matched_phrases.append(ent["phrase"])
                labs = [phrase(l) for l in ent["all_labels"]]
                extra = sorted({t for ph in labs for t in ph if t not in qtok})
                expansions.append({"matched": ent["label"], "lang": ent["lang"], "kind": ent["kind"],
                                   "stable_id": ent["stable_id"], "concept": ent["title"], "labels": ent["all_labels"],
                                   "phrases": labs, "terms": extra})
                covered.update(ent["phrase"])
    content_terms = [t for t in dict.fromkeys(qtok) if not t.isdigit()]
    units = [("concept", e["stable_id"]) for e in expansions] + [("term", t) for t in content_terms if t not in covered]
    weights = {t: 1.0 for t in content_terms}
    for e in expansions:
        for t in e["terms"]:
            if not t.isdigit():
                weights.setdefault(t, EXPANSION_WEIGHT)

    # sources and eligibility for this subject
    all_src = rows(conn, f"select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='source' "
                         "and o.retired_at is null order by o.stable_id", p=p["id"])
    dup_links = {r["source_id"]: r["stable_id"] for r in rows(conn, """select l.source_id, d.stable_id from design_link l
                 join design_object d on d.id=l.target_id where l.project_id=:p and l.type_key='duplicate_of' and l.retired_at is null""", p=p["id"])}
    readable, hidden, eligible, excluded = [], [], [], []
    for s in all_src:
        (readable if core.can_read(conn, subject, s) else hidden).append(s)
    for s in readable:
        why = _eligibility(conn, subject, s, as_of)
        if not why and s["id"] in dup_links:
            why = f"duplicate of {dup_links[s['id']]}"
        (excluded.append((s, why)) if why else eligible.append(s))
    # identical content: keep one, prefer authoritative, then lowest ID
    rank = {"authoritative": 0, "reference": 1, "unknown": 2, "informal": 3}
    by_hash = defaultdict(list)
    for s in eligible:
        by_hash[s["attributes"].get("content_sha256")].append(s)
    keep = []
    for h, group in by_hash.items():
        group.sort(key=lambda s: (rank.get(s["attributes"].get("authority"), 5), s["stable_id"]))
        keep.append(group[0])
        for d in group[1:]:
            excluded.append((d, f"same content as {group[0]['stable_id']} (collapsed duplicate)"))
    eligible = sorted(keep, key=lambda s: s["stable_id"])

    def load_passages(ss):
        out = []
        for s in ss:
            for ps in srcmod.passages(conn, s["id"]):
                toks = tokens((ps["heading"] or "") + " " + ps["body"], keep_stop=False)
                out.append((s, ps, toks))
        return out

    corpus = load_passages(eligible)
    side = load_passages([s for s, _ in excluded])  # scored against the same statistics, never used for answers
    N = max(len(corpus), 1)
    avg = (sum(len(t) for _, _, t in corpus) / N) if corpus else 1.0
    df = Counter()
    for _, _, toks in corpus:
        df.update(set(toks))

    def idf(t):
        return math.log(1 + (N - df.get(t, 0) + 0.5) / (df.get(t, 0) + 0.5))
    # A vocabulary concept is a unit of meaning: it weighs at least as much as the rarest single word in the question,
    # so a name such as "Kade Tower" cannot outweigh what the question is actually about.
    concept_w = max([CONCEPT_WEIGHT] + [idf(v) for k, v in units if k == "term"])
    unit_w = {(k, v): (concept_w if k == "concept" else idf(v)) for k, v in units}
    total_w = sum(unit_w.values())

    def score(s, ps, toks):
        tf = Counter(toks)
        L = len(toks) or 1
        sc, matched = 0.0, []
        for t, w in weights.items():
            f = tf.get(t, 0)
            if not f:
                continue
            idf = math.log(1 + (N - df.get(t, 0) + 0.5) / (df.get(t, 0) + 0.5))
            sc += w * idf * f * (K1 + 1) / (f + K1 * (1 - B + B * L / avg))
            matched.append({"term": t, "via": "query" if w == 1.0 else "vocabulary"})
        concept_hits = []
        for e in expansions:
            if any(contains_phrase(toks, ph) for ph in e["phrases"]):
                concept_hits.append(e["stable_id"])
                sc += 1.0
        covered = sum(unit_w[(kind, v)] for kind, v in units if (kind == "concept" and v in concept_hits) or
                      (kind == "term" and tf.get(v)))
        coverage = covered / total_w if total_w else 0.0
        auth = s["attributes"].get("authority", "unknown")
        mult = AUTHORITY_WEIGHT.get(auth, 1.0)
        return sc * mult, matched, concept_hits, coverage, auth, mult

    def describe(s, ps, toks, eligible_flag, why=None):
        sc, matched, hits, coverage, auth, mult = score(s, ps, toks)
        a = s["attributes"]
        rationale = []
        if matched:
            q = [m["term"] for m in matched if m["via"] == "query"]
            v = [m["term"] for m in matched if m["via"] == "vocabulary"]
            if q:
                rationale.append("matched your words: " + ", ".join(q))
            if v:
                rationale.append("matched through the vocabulary: " + ", ".join(v))
        if hits:
            rationale.append("contains the concept " + ", ".join(hits))
        rationale.append(f"authority {auth} (×{mult})")
        rationale.append(f"covers {round(coverage * 100)}% of the question (rare words count more)")
        window = f"{a.get('effective_from') or '?'} → {a.get('effective_to') or 'open-ended'}"
        return {"source_id": str(s["id"]), "source": s["stable_id"], "title": s["title"], "revision_no": ps["revision_no"],
                "passage_id": str(ps["id"]), "ordinal": ps["ordinal"], "locator": ps["locator"], "heading": ps["heading"],
                "text": ps["body"], "lang": ps["lang"], "score": round(sc, 3), "coverage": round(coverage, 2),
                "authority": auth, "lifecycle": a.get("lifecycle"), "effective": window,
                "original_locator": a.get("locator", ""), "doc_type": a.get("doc_type", ""),
                "rationale": rationale, "eligible": eligible_flag, "excluded_because": why,
                "relevant": sc >= MIN_SCORE and coverage >= MIN_COVERAGE,
                "supporting": sc >= MIN_SCORE and coverage >= SUPPORT_COVERAGE}

    scored = [describe(s, ps, toks, True) for s, ps, toks in corpus]
    scored = [x for x in scored if x["score"] > 0]
    scored.sort(key=lambda x: (-x["score"], x["source"], x["ordinal"]))
    relevant, per_src = [], Counter()
    anchors = {x["source"] for x in scored if x["relevant"]}
    for x in scored:
        if x["source"] in anchors and x["supporting"] and per_src[x["source"]] < 3 and len(relevant) < MAX_PASSAGES:
            relevant.append(x)
            per_src[x["source"]] += 1
    near = [{"source": x["source"], "locator": x["locator"], "heading": x["heading"], "score": x["score"],
             "coverage": x["coverage"]} for x in scored if x not in relevant][:3]
    why_ex = {str(s["id"]): w for s, w in excluded}
    side_scored = [describe(s, ps, toks, False, why_ex[str(s["id"])]) for s, ps, toks in side]
    also_matched, seen_src = [], set()
    for x in sorted([x for x in side_scored if x["relevant"]], key=lambda x: -x["score"]):
        if x["source"] not in seen_src and len(also_matched) < 6:
            also_matched.append(x)
            seen_src.add(x["source"])

    answer = compose(conn, subject, p, relevant, also_matched, amount, query)
    by_label = defaultdict(set)
    for e in expansions:
        by_label[e["matched"].lower()].add(e["stable_id"])
    for lab, cs in by_label.items():
        if len(cs) > 1:
            answer["uncertainty"].insert(0, f"“{lab}” is ambiguous here: it is a label of {', '.join(sorted(cs))}. "
                                            "Qualify it in the vocabulary or ask a more specific question.")
    excluded_list = [{"source": s["stable_id"], "title": s["title"], "reason": w} for s, w in excluded]
    hidden_info = {"count": len(hidden)} if privileged else None
    if privileged:
        hidden_info["sources"] = [{"source": s["stable_id"], "reason": f"not permitted for {subject['handle']}"} for s in hidden]
    ms = round((time.perf_counter() - t0) * 1000, 1)
    by_meaning = None
    if semantic:  # optional and separate: only passages this identity may use, never part of the answer
        from .. import local_models
        by_meaning = local_models.rank(query, [(s, ps) for s, ps, _ in corpus])
    return {"query": query, "as_of": as_of, "amount": amount,
            "subject": {"handle": subject["handle"], "display_name": subject["display_name"], "kind": subject.get("kind"),
                        "simulated": subject.get("simulated"), "role": subject["role"]},
            "expansions": [{k: v for k, v in e.items() if k != "phrases"} for e in expansions],
            "passages": relevant, "near_misses": near, "also_matched_excluded": also_matched, "excluded": excluded_list,
            "hidden": hidden_info, "answer": answer, "state": state_fingerprint(conn, p["id"]),
            "corpus": {"eligible_sources": len(eligible), "passages": len(corpus)},
            "latency_ms": ms, "method": "bm25+vocabulary (deterministic, offline)", "by_meaning": by_meaning}


def compose(conn, subject, p, relevant, also_matched, amount, query) -> dict:
    if not relevant:
        return {"status": "abstained", "reason": "insufficient_evidence",
                "text": "I can't answer this from approved sources you are allowed to read. Ask the content owner, or "
                        "check whether the right source exists and is approved.",
                "facts": [], "citations": [], "uncertainty": [], "conflicts": []}
    # claims attached to the relevant passages
    keys = {(x["source_id"], x["ordinal"]): x for x in relevant}
    src_ids = list({x["source_id"] for x in relevant})
    claims = rows(conn, f"""select {core.OBJECT_COLS}, l.target_id as src_id from design_object o
                            join design_link l on l.source_id=o.id and l.type_key='extracted_from' and l.retired_at is null
                            where l.target_id = any(cast(:s as uuid[])) and o.retired_at is null and {core.visible_sql('o')}
                            order by o.stable_id""", s=src_ids, u=subject["id"])
    facts, stale, interp = [], [], []
    for c in claims:
        a = c["attributes"]
        x = keys.get((str(c["src_id"]), a.get("passage_ordinal") or 1))
        if not x:
            continue
        if a.get("source_revision") and a["source_revision"] < x["revision_no"] and srcmod.text_changed(
                conn, x["source_id"], a["source_revision"], x["revision_no"], a.get("passage_ordinal") or 1):
            stale.append(f"{c['stable_id']} was extracted from revision {a['source_revision']} of {x['source']}; "
                         f"the source is now revision {x['revision_no']}. Re-check the claim.")
            continue
        wrong = claim_mismatch(c["title"], a.get("value"), a.get("unit", ""), x["text"])
        if wrong:
            stale.append(f"{c['stable_id']} was left out: {wrong}. Correct the claim.")
            continue
        if a.get("kind") == "interpretation":
            interp.append(f"{c['stable_id']} is an interpretation, not a rule: “{c['title']}”.")
            continue
        facts.append({"claim": c["stable_id"], "claim_id": str(c["id"]), "text": c["title"], "key": a.get("claim_key", ""),
                      "value": a.get("value"), "unit": a.get("unit", ""), "applies_to": a.get("applies_to", ""),
                      "verification": a.get("verification", "unverified"), "source": x["source"],
                      "source_id": x["source_id"], "locator": x["locator"], "revision_no": x["revision_no"],
                      "authority": x["authority"]})
    # conflicts between eligible sources on the same claim key
    conflicts, keep = [], []
    groups = defaultdict(list)
    for f in facts:
        groups[f["key"] or f["claim"]].append(f)
    abstain_conflict = False
    for k, fs in groups.items():
        vals = {str(f["value"]) for f in fs}
        if len(vals) <= 1:
            keep.extend(fs)
            continue
        auth = [f for f in fs if f["authority"] == "authoritative"]
        if len({f["source"] for f in auth}) == 1:
            keep.extend(auth)
            conflicts.append({"key": k, "resolved": True, "kept": auth[0]["source"],
                              "values": [{"source": f["source"], "value": f["value"]} for f in fs],
                              "note": f"{auth[0]['source']} is marked authoritative; the other value(s) are set aside."})
        else:
            abstain_conflict = True
            conflicts.append({"key": k, "resolved": False,
                              "values": [{"source": f["source"], "value": f["value"], "authority": f["authority"]} for f in fs],
                              "note": "Two approved, in-force sources disagree and neither is marked authoritative."})
    uncertainty = stale + interp
    for x in also_matched:
        uncertainty.append(f"{x['source']} also matches but was not used: {x['excluded_because']}.")
    unverified = [f for f in keep if f["verification"] != "verified"]
    for f in unverified:
        uncertainty.append(f"{f['claim']} has not been verified against its source.")
    citations = [{"source": x["source"], "source_id": x["source_id"], "revision_no": x["revision_no"], "locator": x["locator"],
                  "title": x["title"], "effective": x["effective"]} for x in relevant]
    if abstain_conflict:
        c = [c for c in conflicts if not c["resolved"]][0]
        vals = "; ".join(f"{v['source']} says {v['value']}" for v in c["values"])
        return {"status": "abstained", "reason": "conflicting_sources",
                "text": f"The sources disagree on {c['key']} ({vals}). Decide which source is authoritative, or "
                        "supersede the outdated one, before this can be answered.",
                "facts": facts, "citations": citations, "uncertainty": uncertainty, "conflicts": conflicts}
    lines = []
    keep.sort(key=lambda f: (0 if f["key"].endswith("limit_eur") else 1, f["key"], f["claim"]))
    for f in keep:
        ref = f"[{f['source']} {f['locator']}]"
        try:
            v = float(f["value"])
        except (TypeError, ValueError):
            v = None
        if amount is not None and v is not None and f["key"].endswith("limit_eur"):
            who = f["applies_to"] or "this role"
            if amount <= v:
                lines.append(f"Yes. {money(amount)} is within the {money(v)} limit for the {who}. {ref}")
            else:
                lines.append(f"No. {money(amount)} is above the {money(v)} limit for the {who}. {ref}")
        elif amount is not None and v is not None and f["key"].endswith("above_eur"):
            if amount > v:
                lines.append(f"Because {money(amount)} is above {money(v)}: {f['text']} {ref}")
        else:
            lines.append(f"{f['text']} {ref}")
    # The best passage leads. If it carries no extracted claim, quote it verbatim rather than let a weaker
    # passage's claims speak first.
    top = relevant[0]
    if not any(f["source"] == top["source"] and f["locator"] == top["locator"] for f in keep):
        lines.insert(0, f"“{top['text']}” [{top['source']} {top['locator']}]")
        uncertainty.append(f"{top['source']} {top['locator']} is quoted directly: no claim has been extracted from it yet.")
    return {"status": "answered", "reason": None, "text": "\n".join(lines), "facts": keep, "citations": citations,
            "uncertainty": uncertainty, "conflicts": conflicts}


# ---------------------------------------------------------------- runs, comparisons, saved answers

def run_and_save(conn: Connection, actor: dict, project_id, query: str, as_handle=None, as_of=None, label: str = "",
                 diagnostics: bool = False, semantic: bool = False) -> dict:
    r = retrieve(conn, actor, project_id, query, as_handle, as_of, diagnostics, semantic=semantic)
    p = core.load_project(conn, actor, project_id)
    subj = row(conn, "select id from app_user where handle=:h", h=r["subject"]["handle"])
    saved = row(conn, """insert into retrieval_run(workspace_id, project_id, actor_id, as_user_id, query, as_of, label, config, result, latency_ms)
                         values (:w,:p,:a,:s,:q,cast(:d as date),:l,cast(:c as jsonb),cast(:r as jsonb),:ms) returning id, created_at""",
                w=p["workspace_id"], p=p["id"], a=actor["id"], s=subj["id"], q=query, d=r["as_of"], l=label,
                c=jsonb({"state": r["state"], "diagnostics": diagnostics}), r=jsonb(r), ms=r["latency_ms"])
    r["run_id"] = str(saved["id"])
    r["saved_at"] = saved["created_at"]
    return r


def list_runs(conn: Connection, actor: dict, project_id, limit: int = 30) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    out = rows(conn, """select r.id, r.query, r.as_of, r.label, r.created_at, r.latency_ms, u.handle as as_user,
                               r.result->'answer'->>'status' as status, r.result->>'state' as state
                        from retrieval_run r left join app_user u on u.id=r.as_user_id
                        where r.project_id=:p order by r.created_at desc limit :l""", p=p["id"], l=min(limit, 200))
    return out


def get_run(conn: Connection, actor: dict, run_id) -> dict:
    r = row(conn, "select * from retrieval_run where id=cast(:i as uuid)", i=str(run_id))
    if not r:
        raise ApiError(404, "not_found", "Run not found.")
    core.load_project(conn, actor, r["project_id"])
    res = r["result"]
    _redact_for(conn, actor, r["project_id"], res)
    res["run_id"] = str(r["id"])
    res["saved_at"] = r["created_at"]
    res["label"] = r["label"]
    return res


def _redact_for(conn, actor, project_id, res):
    """Cached results are filtered by the reader's current permissions, not the permissions at run time."""
    p = core.load_project(conn, actor, project_id)
    if core.role_in(conn, actor, p["workspace_id"]) == "owner":
        return
    hidden = {str(h) for h in core.hidden_ids(conn, actor, p["workspace_id"])}
    if not hidden:
        return
    sids = {r["stable_id"] for r in rows(conn, "select stable_id from design_object where id = any(cast(:h as uuid[]))",
                                         h=list(hidden))}
    blob = json.dumps(res, default=str)
    touched = any(h in blob for h in hidden) or any(re.search(rf"\b{re.escape(x)}\b", blob) for x in sids)
    if not touched:
        return
    res["passages"] = [x for x in res.get("passages", []) if x["source_id"] not in hidden]
    res["also_matched_excluded"] = [x for x in res.get("also_matched_excluded", []) if x["source_id"] not in hidden]
    res["near_misses"] = [x for x in res.get("near_misses", []) if x["source"] not in sids]
    res["excluded"] = [x for x in res.get("excluded", []) if x["source"] not in sids]
    ans = res.get("answer") or {}
    # The composed answer may quote or cite what this reader may not see: withhold it rather than edit it.
    res["answer"] = {"status": "withheld", "reason": "redacted_for_reader",
                     "text": "This saved run used records you are not allowed to read, so its answer is withheld. "
                             "Run the question again to get an answer from your own sources.",
                     "facts": [f for f in ans.get("facts", []) if f["source_id"] not in hidden],
                     "citations": [c for c in ans.get("citations", []) if c["source_id"] not in hidden],
                     "uncertainty": [], "conflicts": []}
    res["hidden"] = None
    res["redacted"] = True


def compare_runs(conn: Connection, actor: dict, a_id, b_id) -> dict:
    a, b = get_run(conn, actor, a_id), get_run(conn, actor, b_id)

    def keyset(r):
        return {(x["source"], x["locator"]) for x in r["passages"]}
    ka, kb = keyset(a), keyset(b)
    return {"before": {"run_id": a["run_id"], "query": a["query"], "subject": a["subject"], "status": a["answer"]["status"],
                       "reason": a["answer"].get("reason"), "text": a["answer"]["text"], "state": a["state"],
                       "sources": sorted({x["source"] for x in a["passages"]})},
            "after": {"run_id": b["run_id"], "query": b["query"], "subject": b["subject"], "status": b["answer"]["status"],
                      "reason": b["answer"].get("reason"), "text": b["answer"]["text"], "state": b["state"],
                      "sources": sorted({x["source"] for x in b["passages"]})},
            "passages_added": sorted(kb - ka), "passages_removed": sorted(ka - kb),
            "status_changed": a["answer"]["status"] != b["answer"]["status"],
            "same_question": a["query"] == b["query"] and a["subject"]["handle"] == b["subject"]["handle"]}


def save_comparison(conn: Connection, actor: dict, project_id, before_id, after_id, note: str) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    cmp = compare_runs(conn, actor, before_id, after_id)
    r = row(conn, """insert into retrieval_comparison(project_id, before_run_id, after_run_id, note, created_by)
                     values (:p, cast(:a as uuid), cast(:b as uuid), :n, :u) returning id, created_at""",
            p=p["id"], a=str(before_id), b=str(after_id), n=note, u=actor["id"])
    core.audit(conn, actor, p["workspace_id"], p["id"], "compare", "retrieval", r["id"],
               f"Saved retrieval comparison: {cmp['before']['status']} → {cmp['after']['status']}", note)
    return {"id": str(r["id"]), **cmp}


def list_comparisons(conn: Connection, actor: dict, project_id) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    out = []
    for c in rows(conn, "select * from retrieval_comparison where project_id=:p order by created_at desc", p=p["id"]):
        try:
            out.append({"id": str(c["id"]), "note": c["note"], "created_at": c["created_at"],
                        **compare_runs(conn, actor, c["before_run_id"], c["after_run_id"])})
        except ApiError:
            continue
    return out


def save_answer(conn: Connection, actor: dict, run_id, workflow: str = "") -> dict:
    r = get_run(conn, actor, run_id)
    pid = row(conn, "select project_id from retrieval_run where id=cast(:i as uuid)", i=str(run_id))["project_id"]
    core.load_project(conn, actor, pid, write=True)
    if r["answer"]["status"] != "answered":
        raise ApiError(422, "not_answered", "Only an answered question can be saved as a reusable answer.")
    subj = row(conn, "select id from app_user where handle=:h", h=r["subject"]["handle"])
    cited = [{"source_id": c["source_id"], "source": c["source"], "revision_no": c["revision_no"]} for c in r["answer"]["citations"]]
    cited += [{"claim_id": f["claim_id"], "claim": f["claim"]} for f in r["answer"]["facts"]]
    a = row(conn, """insert into answer_record(project_id, question, as_user_id, run_id, answer, cited, workflow, validated_by)
                     values (:p,:q,:s,cast(:r as uuid),cast(:a as jsonb),cast(:c as jsonb),:w,:u) returning id""",
            p=pid, q=r["query"], s=subj["id"], r=str(run_id), a=jsonb(r["answer"]), c=jsonb(cited), w=workflow, u=actor["id"])
    return {"id": str(a["id"])}


def answers(conn: Connection, actor: dict, project_id) -> list[dict]:
    """Saved answers with their current validity: source revised, superseded, or access removed."""
    p = core.load_project(conn, actor, project_id)
    out = []
    for a in rows(conn, """select a.*, u.handle as as_user from answer_record a left join app_user u on u.id=a.as_user_id
                           where a.project_id=:p order by a.created_at desc""", p=p["id"]):
        subj = {"id": a["as_user_id"], "handle": a["as_user"]}
        reasons = []
        for c in a["cited"]:
            if "source_id" in c:
                s = row(conn, f"select {core.OBJECT_COLS} from design_object o where o.id=cast(:i as uuid)", i=c["source_id"])
                if not s or s["retired_at"]:
                    reasons.append(f"{c['source']} was removed")
                    continue
                cur = srcmod.passage_revision(conn, s["id"])
                if cur and cur > c["revision_no"] and srcmod.text_changed(conn, s["id"], c["revision_no"], cur):
                    reasons.append(f"{c['source']} text changed (revision {c['revision_no']} → {cur})")
                if s["attributes"].get("lifecycle") in ("superseded", "archived"):
                    reasons.append(f"{c['source']} is now {s['attributes']['lifecycle']}")
                if not core.can_read(conn, subj, s):
                    reasons.append(f"{a['as_user']} can no longer read {c['source']}")
        visible_to_reader = all(core.can_read(conn, actor, row(conn, f"select {core.OBJECT_COLS} from design_object o where o.id=cast(:i as uuid)", i=c["source_id"]) or {"visibility": "project"})
                                for c in a["cited"] if "source_id" in c)
        out.append({"id": str(a["id"]), "question": a["question"], "as_user": a["as_user"], "workflow": a["workflow"],
                    "validated_at": a["validated_at"], "status": "needs_revalidation" if reasons else "current",
                    "reasons": reasons, "answer": a["answer"] if visible_to_reader else {"text": "(restricted)"},
                    "run_id": str(a["run_id"]) if a["run_id"] else None})
    return out


def revalidate(conn: Connection, actor: dict, answer_id) -> dict:
    a = row(conn, "select * from answer_record where id=cast(:i as uuid)", i=str(answer_id))
    if not a:
        raise ApiError(404, "not_found", "Answer not found.")
    p = core.load_project(conn, actor, a["project_id"], write=True)
    as_user = row(conn, "select handle from app_user where id=:i", i=a["as_user_id"])["handle"]
    r = run_and_save(conn, actor, p["id"], a["question"], as_user, label="revalidation")
    if r["answer"]["status"] == "answered":
        cited = [{"source_id": c["source_id"], "source": c["source"], "revision_no": c["revision_no"]} for c in r["answer"]["citations"]]
        cited += [{"claim_id": f["claim_id"], "claim": f["claim"]} for f in r["answer"]["facts"]]
        from sqlalchemy import text
        conn.execute(text("""update answer_record set answer=cast(:a as jsonb), cited=cast(:c as jsonb), run_id=cast(:r as uuid),
                             validated_at=now(), validated_by=:u where id=:i"""),
                     dict(a=jsonb(r["answer"]), c=jsonb(cited), r=r["run_id"], u=actor["id"], i=a["id"]))
    return {"answer_id": str(a["id"]), "new_status": r["answer"]["status"], "run_id": r["run_id"],
            "text": r["answer"]["text"], "previous": a["answer"].get("text")}
