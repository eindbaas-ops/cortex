"""Ontology rules for the case: cardinality, required relations, and answering a question by traversal."""
from __future__ import annotations

from sqlalchemy.engine import Connection

from .. import core
from ..db import rows
from ..registry import LINK_TYPES

# relations each real object must have (min, max)
REQUIRED = {"work_order": [("located_in", 1, 1), ("supplied_by", 0, 1)],
            "policy": [("owns", 1, None, "in")],
            "approval": [("requires_approval_from", 1, None)]}

RELATION_GUIDE = [
    {"key": "classified_as", "label": "is a", "meaning": "Classification: the object is an instance of a concept.",
     "example": "BLD-001 Kade Tower is a residential building (CON-020)."},
    {"key": "part_of", "label": "is part of", "meaning": "Composition between real things.",
     "example": "BLD-004 Kade Tower block B is part of BLD-001 Kade Tower."},
    {"key": "owns", "label": "owns", "meaning": "Accountability: the role decides about it.",
     "example": "ROLE-005 Head of Operations owns POL-001."},
    {"key": "requires_approval_from", "label": "requires approval from", "meaning": "Governance: work cannot proceed without that role.",
     "example": "APR-002 requires approval from ROLE-002 Regional director."},
]


def validate_model(conn: Connection, actor: dict, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    objs = rows(conn, f"select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.retired_at is null and {core.visible_sql('o')}",
                p=p["id"], u=actor["id"])
    links = rows(conn, "select type_key, source_id, target_id, confidence from design_link where project_id=:p and retired_at is null", p=p["id"])
    violations = []
    for o in objs:
        for rule in REQUIRED.get(o["type_key"], []):
            t, lo, hi = rule[0], rule[1], rule[2]
            inbound = len(rule) > 3 and rule[3] == "in"
            n = sum(1 for l in links if l["type_key"] == t and (l["target_id"] if inbound else l["source_id"]) == o["id"])
            if n < lo or (hi is not None and n > hi):
                want = f"exactly {lo}" if lo == hi else (f"at least {lo}" if hi is None else f"{lo}–{hi}")
                violations.append({"object": o["stable_id"], "relation": t, "count": n,
                                   "message": f"{o['stable_id']} has {n} '{t}' link(s); needs {want}."})
    inferred = [l for l in links if l["confidence"] == "inferred"]
    cards = [{"key": l.key, "label": l.label, "inverse": l.inverse_label, "from": list(l.source_types), "to": list(l.target_types),
              "max_out": l.max_out} for l in LINK_TYPES if l.key in ("classified_as", "part_of", "owns", "requires_approval_from",
                                                                      "located_in", "supplied_by", "governs", "requires_evidence")]
    return {"violations": violations, "inferred_awaiting": len(inferred), "relations": RELATION_GUIDE, "rules": cards}


def answer_work_order(conn: Connection, actor: dict, project_id, wo_sid: str) -> dict:
    """Who must approve this work order and what evidence is required? Answered from the graph only."""
    p = core.load_project(conn, actor, project_id)
    wo = core.find_by_stable_id(conn, actor, p["id"], wo_sid)
    if not wo:
        return {"approver": None, "evidence": [], "path": [], "summary": f"{wo_sid} not found."}
    path = []

    def out(src, t):
        return rows(conn, f"""select d.id, d.stable_id, d.title, d.type_key, d.attributes, l.confidence from design_link l
                              join design_object d on d.id=l.target_id where l.source_id=:s and l.type_key=:t and l.retired_at is null
                              and d.retired_at is null and {core.visible_sql('d')}""", s=src, t=t, u=actor["id"])

    def inn(dst, t):
        return rows(conn, f"""select s.id, s.stable_id, s.title, s.type_key, s.attributes, l.confidence from design_link l
                              join design_object s on s.id=l.source_id where l.target_id=:d and l.type_key=:t and l.retired_at is null
                              and s.retired_at is null and {core.visible_sql('s')}""", d=dst, t=t, u=actor["id"])
    pols = inn(wo["id"], "governs")
    for pol in pols:
        path.append(f"{pol['stable_id']} governs {wo_sid}")
    amount = wo["attributes"].get("amount_eur")
    approver, evidence = None, []
    for pol in pols:
        limit = pol["attributes"].get("threshold_eur")
        for e in out(pol["id"], "requires_evidence"):
            evidence.append(e["stable_id"] + " " + e["title"])
            path.append(f"{pol['stable_id']} requires {e['stable_id']}")
        for apr in out(pol["id"], "governs"):
            if apr["type_key"] != "approval":
                continue
            lim = apr["attributes"].get("limit_eur")
            fits = amount is not None and ((lim is not None and amount <= lim) or (lim is None and limit is not None and amount > limit))
            if fits:
                for r in out(apr["id"], "requires_approval_from"):
                    approver = r["stable_id"] + " " + r["title"]
                    path.append(f"{apr['stable_id']} requires approval from {r['stable_id']} (amount {amount} vs limit {lim or limit})")
    direct = out(wo["id"], "requires_approval_from")
    if not approver and direct:
        approver = direct[0]["stable_id"] + " " + direct[0]["title"] + (" (inferred)" if direct[0]["confidence"] == "inferred" else "")
        path.append(f"{wo_sid} requires approval from {direct[0]['stable_id']} (direct link)")
    if amount is None:
        summary = f"{wo_sid} has no amount, so the approval step cannot be determined."
    elif not pols:
        summary = f"No policy governs {wo_sid} yet."
    else:
        summary = f"Approver: {approver or 'unknown'}. Evidence: {len(evidence)} item(s)."
    return {"work_order": wo_sid, "amount": amount, "approver": approver, "evidence": sorted(set(evidence)), "path": path,
            "summary": summary}
