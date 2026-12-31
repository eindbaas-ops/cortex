"""Read a project's own flows, however they were recorded, so models can be generated from them.

Three ways of recording a flow are in use, and none is rewritten here:
- a 'process' object with `steps`;
- a 'feature' with `scope` (its steps), `actor`, `inputs` and `outputs`, grouped by "is a" a concept;
- a 'concept' whose definition reads "Starts with: … Steps: a; b; c. Ends with: …", grouped by "is narrower than" a concept.

Hand-overs come from depends_on and flows_to links, and from 'related' links between flow concepts. 'related' has no
direction of its own: it is drawn as a hand-over only where its written reason says so, otherwise as a plain relation.
"""
from __future__ import annotations

import re

LABELS = ("Starts with", "Steps", "Ends with", "Proof kept", "Status")
_PART = re.compile(r"(?:^|(?<=[.;]\s))(" + "|".join(LABELS) + r"):\s*", re.I)
_HANDOVER = re.compile(r"\b(hand[\s-]?overs?|hands? (?:it |them )?over|starts?|is followed by|leads to|passes (?:it )?to|goes (?:in)?to|triggers?)\b", re.I)


def parse_definition(text: str) -> dict:
    """{'starts with': …, 'steps': […], 'ends with': …} from the written form; empty when it is not a flow."""
    marks = list(_PART.finditer(text or ""))
    out = {}
    for i, m in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(text)
        out[m.group(1).lower()] = text[m.end():end].strip().rstrip(".").strip()
    if "steps" not in out:
        return {}
    out["steps"] = [s.strip() for s in out["steps"].split(";") if s.strip()]
    return out


def is_handover(rationale: str) -> bool:
    return bool(_HANDOVER.search(rationale or ""))


def read(o: dict) -> dict | None:
    """The flow an object describes, or None."""
    a, t = o["attributes"], o["type_key"]
    if t == "process":
        return {"steps": a.get("steps") or [], "actor": "", "start": "", "end": "", "inputs": [], "outputs": []}
    if t == "feature" and a.get("scope"):
        return {"steps": a["scope"], "actor": a.get("actor", ""), "start": "", "end": "", "inputs": a.get("inputs") or [], "outputs": a.get("outputs") or []}
    if t == "concept":
        d = parse_definition(a.get("definition", ""))
        if d:
            return {"steps": d["steps"], "actor": "", "start": d.get("starts with", ""), "end": d.get("ends with", ""), "inputs": [],
                    "outputs": [d["proof kept"]] if d.get("proof kept") else []}
    return None


def collect(objs: list[dict], links: list[dict]) -> dict:
    """{'flows': {id: (object, flow)}, 'group_of': {flow id: group object}, 'groups': [objects]}"""
    by = {o["id"]: o for o in objs}
    flows = {o["id"]: (o, f) for o in objs if (f := read(o)) is not None}
    group_of = {}
    for l in links:
        want = {"classified_as": ("feature", "process"), "broader": ("concept",)}.get(l["type_key"])
        s, t = by.get(l["source_id"]), by.get(l["target_id"])
        if want and s and t and s["id"] in flows and s["type_key"] in want and t["type_key"] == "concept" and t["id"] not in flows:
            group_of.setdefault(s["id"], t)
    linked = {x for l in links if l["type_key"] in ("depends_on", "flows_to") for x in (l["source_id"], l["target_id"])}
    # one feature on its own is a specification, not a map of flows
    feats = [i for i, (o, _) in flows.items() if o["type_key"] == "feature"]
    if len(feats) == 1 and feats[0] not in group_of and feats[0] not in linked:
        flows.pop(feats[0])
    groups = sorted({g["id"]: g for g in group_of.values()}.values(), key=lambda g: g["stable_id"])
    return {"flows": flows, "group_of": group_of, "groups": groups}
