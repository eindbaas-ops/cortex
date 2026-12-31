"""Quality, freshness and lifecycle queue. Every measure carries numerator, denominator and the records."""
from __future__ import annotations

from collections import defaultdict
from datetime import date

from sqlalchemy.engine import Connection

from .. import core
from ..db import rows
from . import templates as T
from .sources import metadata_issues
from .text import claim_mismatch


def _rec(o, why):
    return {"id": str(o["id"]), "stable_id": o["stable_id"], "title": o["title"], "type_key": o["type_key"], "why": why}


def queue(conn: Connection, actor: dict, project_id, today: str | None = None) -> dict:
    p = core.load_project(conn, actor, project_id)
    today = today or date.today().isoformat()
    objs = rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.retired_at is null
                          and {core.visible_sql('o')} order by o.stable_id""", p=p["id"], u=actor["id"])
    srcs = [o for o in objs if o["type_key"] == "source"]
    live = [s for s in srcs if s["attributes"].get("lifecycle") not in ("archived", "superseded")]
    approved = [s for s in srcs if s["attributes"].get("lifecycle") == "approved"]
    in_force = [s for s in approved if (not s["attributes"].get("effective_from") or s["attributes"]["effective_from"] <= today)
                and (not s["attributes"].get("effective_to") or s["attributes"]["effective_to"] >= today)]
    measures = []

    def m(key, label, records, denom, action):
        measures.append({"key": key, "label": label, "numerator": len(records), "denominator": denom, "records": records,
                         "action": action})

    guidance = [o for o in objs if (o["type_key"] == "source" and o["attributes"].get("lifecycle") == "approved")
                or (o["type_key"] == "artefact" and o["attributes"].get("lifecycle") == "approved")]
    m("expired_guidance", "Approved guidance past its review date",
      [_rec(o, f"review date {o['attributes']['review_date']}") for o in guidance
       if o["attributes"].get("review_date") and o["attributes"]["review_date"] < today], len(guidance),
      "Review the content and set a new review date, or supersede it.")
    m("missing_owner", "Sources without an owner", [_rec(s, "no owner") for s in live if not s["attributes"].get("owner")],
      len(live), "Name an accountable owner (a role, not a person's name).")
    m("missing_metadata", "Approved sources missing required metadata",
      [_rec(s, "; ".join(i["field"] for i in metadata_issues(s) if i["code"] == "missing_field"))
       for s in approved if any(i["code"] == "missing_field" for i in metadata_issues(s))], len(approved),
      "Fill in the missing fields in the Sources inspector.")
    # conflicting claims among approved, in-force sources
    claims = rows(conn, f"""select {core.OBJECT_COLS}, l.target_id as src_id from design_object o
                            join design_link l on l.source_id=o.id and l.type_key='extracted_from' and l.retired_at is null
                            where o.project_id=:p and o.retired_at is null and o.attributes->>'kind' = 'claim'
                            and {core.visible_sql('o')}""", p=p["id"], u=actor["id"])
    force_ids = {s["id"] for s in in_force}
    by_key = defaultdict(list)
    for c in claims:
        if c["src_id"] in force_ids and c["attributes"].get("claim_key"):
            by_key[c["attributes"]["claim_key"]].append(c)
    names = {s["id"]: s for s in srcs}
    conflicts = []
    for k, cs in by_key.items():
        if len({str(c["attributes"].get("value")) for c in cs}) > 1:
            auth = {c["src_id"] for c in cs if names[c["src_id"]]["attributes"].get("authority") == "authoritative"}
            if len(auth) != 1:
                for c in cs:
                    conflicts.append(_rec(names[c["src_id"]], f"{k} = {c['attributes'].get('value')} ({c['stable_id']})"))
    m("conflicting_claims", "In-force sources that disagree on a rule", conflicts, len(by_key),
      "Mark one source authoritative or supersede the outdated one with an end date.")
    on_approved = [c for c in claims if c["src_id"] in {s["id"] for s in approved}]
    m("unverified_claims", "Claims on approved sources not yet verified",
      [_rec(c, "unverified") for c in on_approved if c["attributes"].get("verification", "unverified") == "unverified"],
      len(on_approved), "Read the passage and mark the claim verified or disputed.")
    from . import sources as srcmod
    texts = {s["id"]: {x["ordinal"]: x["body"] for x in srcmod.passages(conn, s["id"])} for s in approved}
    wrong = [(c, claim_mismatch(c["title"], c["attributes"].get("value"), c["attributes"].get("unit", ""),
                                texts[c["src_id"]].get(c["attributes"].get("passage_ordinal") or 1, ""))) for c in on_approved]
    m("claim_mismatch", "Claims whose amount differs from their passage", [_rec(c, w) for c, w in wrong if w], len(on_approved),
      "Read the passage, then correct the claim's wording and value.")
    known = {o["stable_id"] for o in objs if o["type_key"] == "source"}
    arts = [o for o in objs if o["type_key"] == "artefact" and T.SRC_REF.search(o["attributes"].get("body") or "")]
    m("broken_references", "Artefacts citing sources that do not exist or were retired",
      [_rec(a, ", ".join(sorted(set(T.SRC_REF.findall(a["attributes"]["body"])) - known))) for a in arts
       if set(T.SRC_REF.findall(a["attributes"]["body"])) - known], len(arts), "Fix or remove the citation.")
    dup_marked = {r["source_id"] for r in rows(conn, "select source_id from design_link where project_id=:p and type_key='duplicate_of' and retired_at is null", p=p["id"])}
    by_hash = defaultdict(list)
    for s in live:
        by_hash[s["attributes"].get("content_sha256")].append(s)
    dups = []
    for h, group in by_hash.items():
        if h and len(group) > 1:
            group.sort(key=lambda s: (s["attributes"].get("authority") != "authoritative", s["stable_id"]))
            for s in group[1:]:
                if s["id"] not in dup_marked and s["attributes"].get("authority") != "duplicate":
                    dups.append(_rec(s, f"same content as {group[0]['stable_id']}"))
    m("duplicates", "Duplicate copies not marked or archived", dups, len(live),
      "Link 'is a duplicate of' the original, or archive the copy.")
    from .retrieval import answers
    ans = answers(conn, actor, p["id"])
    m("stale_answers", "Saved answers that need revalidation",
      [{"id": a["id"], "stable_id": "ANS", "title": a["question"], "type_key": "answer", "why": "; ".join(a["reasons"])}
       for a in ans if a["status"] != "current"], len(ans), "Revalidate the answer in Retrieval.")
    inferred = rows(conn, """select l.id, s.stable_id || ' → ' || d.stable_id as stable_id, lt.label as title from design_link l
                             join design_object s on s.id=l.source_id join design_object d on d.id=l.target_id join link_type lt on lt.key=l.type_key
                             where l.project_id=:p and l.confidence='inferred' and l.retired_at is null""", p=p["id"])
    total_links = rows(conn, "select count(*) as n from design_link where project_id=:p and retired_at is null", p=p["id"])[0]["n"]
    m("inferred_links", "Inferred relationships awaiting confirmation",
      [{"id": str(i["id"]), "stable_id": i["stable_id"], "title": i["title"], "type_key": "link", "why": "inferred"} for i in inferred],
      total_links, "Confirm or remove the relationship on the map.")
    return {"as_of": today, "measures": measures, "open_items": sum(x["numerator"] for x in measures)}
