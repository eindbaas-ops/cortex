"""Controlled vocabulary on top of design objects of type 'concept'.

Concepts keep stable IDs and revisions like any design object. Hierarchy is the 'broader' link (acyclic),
association is 'related'. A merge retires the absorbed concept, moves its labels and links to the survivor and
keeps a redirect, so the old ID and its revisions stay resolvable.
"""
from __future__ import annotations

from collections import defaultdict

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import rows, scalar
from .text import fold, phrase

LABEL_FIELDS = (("pref_label_en", "en", "preferred"), ("pref_label_nl", "nl", "preferred"),
                ("alt_en", "en", "synonym"), ("alt_nl", "nl", "synonym"))


def labels_of(c: dict) -> list[dict]:
    a = c["attributes"]
    out = []
    for field, lang, kind in LABEL_FIELDS:
        v = a.get(field)
        for lab in ([v] if isinstance(v, str) else (v or [])):
            if lab and lab.strip():
                out.append({"label": lab.strip(), "lang": lang, "kind": kind, "field": field})
    if not any(l["kind"] == "preferred" for l in out):
        out.insert(0, {"label": c["title"], "lang": "en", "kind": "preferred", "field": "title"})
    return out


def concepts(conn: Connection, project_id, include_retired: bool = False) -> list[dict]:
    return rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='concept'
                          {'' if include_retired else 'and o.retired_at is null'} order by o.stable_id""", p=project_id)


def vocabulary(conn: Connection, actor: dict, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    cs = concepts(conn, p["id"])
    retired = [c for c in concepts(conn, p["id"], include_retired=True) if c["retired_at"]]
    links = rows(conn, """select l.id, l.type_key, l.source_id, l.target_id, l.confidence from design_link l
                          join design_object s on s.id=l.source_id join design_object d on d.id=l.target_id
                          where l.project_id=:p and l.retired_at is null and l.type_key in ('broader','related')
                            and s.type_key='concept' and d.type_key='concept'""", p=p["id"])
    usage = {r["target_id"]: r["n"] for r in rows(conn, """select l.target_id, count(*) as n from design_link l
                     where l.project_id=:p and l.retired_at is null and l.type_key='classified_as' group by l.target_id""", p=p["id"])}
    for c in cs:
        c["labels"] = labels_of(c)
        c["broader"] = [str(l["target_id"]) for l in links if l["type_key"] == "broader" and l["source_id"] == c["id"]]
        c["narrower"] = [str(l["source_id"]) for l in links if l["type_key"] == "broader" and l["target_id"] == c["id"]]
        c["related"] = [str(l["target_id"] if l["source_id"] == c["id"] else l["source_id"]) for l in links
                        if l["type_key"] == "related" and c["id"] in (l["source_id"], l["target_id"])]
        c["usage"] = usage.get(c["id"], 0)
    redirects = [{"stable_id": c["stable_id"], "title": c["title"], "redirect_to": c["attributes"].get("redirect_to"),
                  "id": str(c["id"])} for c in retired if c["attributes"].get("redirect_to")]
    return {"concepts": cs, "links": links, "issues": issues(cs, links), "redirects": redirects,
            "facets": sorted({c["attributes"].get("facet", "general") for c in cs})}


def issues(cs: list[dict], links: list[dict]) -> dict:
    by_id = {c["id"]: c for c in cs}
    # cycles in the broader hierarchy
    edges = defaultdict(list)
    for l in links:
        if l["type_key"] == "broader":
            edges[l["source_id"]].append(l["target_id"])
    cycles, color, stack = [], {}, []

    def dfs(n):
        color[n] = 1
        stack.append(n)
        for m in edges.get(n, []):
            if color.get(m) == 1:
                cyc = stack[stack.index(m):] + [m]
                cycles.append([by_id[i]["stable_id"] for i in cyc if i in by_id])
            elif color.get(m) is None:
                dfs(m)
        stack.pop()
        color[n] = 2

    for n in list(edges):
        if color.get(n) is None:
            dfs(n)
    # the same label on more than one concept within a facet
    seen = defaultdict(list)
    for c in cs:
        for lab in labels_of(c):
            seen[(c["attributes"].get("facet", "general"), lab["lang"], fold(lab["label"]))].append(c)
    ambiguous = []
    for (facet, lang, lab), owners in sorted(seen.items()):
        ids = sorted({o["stable_id"] for o in owners})
        if len(ids) > 1:
            ambiguous.append({"label": lab, "lang": lang, "facet": facet, "concepts": ids})
    # no broader concept, not a top concept, no narrower concepts
    has_narrower = {l["target_id"] for l in links if l["type_key"] == "broader"}
    has_broader = {l["source_id"] for l in links if l["type_key"] == "broader"}
    orphans = [c["stable_id"] for c in cs if c["id"] not in has_broader and c["id"] not in has_narrower
               and not c["attributes"].get("top_concept")]
    missing_def = [c["stable_id"] for c in cs if not c["attributes"].get("definition")]
    return {"cycles": cycles, "ambiguous_labels": ambiguous, "orphans": orphans, "missing_definitions": missing_def,
            "total": len(cycles) + len(ambiguous) + len(orphans)}


def label_index(conn: Connection, project_id) -> list[dict]:
    """(phrase tokens, concept) pairs used for query expansion, longest phrases first."""
    out = []
    for c in concepts(conn, project_id):
        labs = labels_of(c)
        for lab in labs:
            ph = phrase(lab["label"])
            if ph:
                out.append({"phrase": ph, "label": lab["label"], "lang": lab["lang"], "kind": lab["kind"],
                            "concept_id": str(c["id"]), "stable_id": c["stable_id"], "title": c["title"],
                            "all_labels": [l["label"] for l in labs]})
    out.sort(key=lambda x: -len(x["phrase"]))
    return out


def add_label(conn: Connection, actor: dict, concept_id, label: str, lang: str, kind: str, expected_version: int,
              reason: str = "") -> dict:
    c = core.load_object(conn, actor, concept_id, write=True)
    if c["type_key"] != "concept":
        raise ApiError(422, "not_a_concept", "Labels belong to concepts.")
    label = (label or "").strip()
    if not label:
        raise ApiError(422, "invalid_label", "A label is required.")
    if lang not in ("en", "nl") or kind not in ("preferred", "synonym"):
        raise ApiError(422, "invalid_label", "Language is en or nl; kind is preferred or synonym.")
    for lab in labels_of(c):
        if fold(lab["label"]) == fold(label) and lab["lang"] == lang:
            raise ApiError(409, "duplicate_label", f"{c['stable_id']} already has the label '{label}'.")
    field = f"pref_label_{lang}" if kind == "preferred" else f"alt_{lang}"
    attrs = {}
    if kind == "preferred":
        old = c["attributes"].get(field)
        attrs[field] = label
        if old:  # keep the old preferred label as a synonym
            attrs[f"alt_{lang}"] = list(dict.fromkeys((c["attributes"].get(f"alt_{lang}") or []) + [old]))
    else:
        attrs[field] = list(dict.fromkeys((c["attributes"].get(field) or []) + [label]))
    return core.update_object(conn, actor, c["id"], expected_version, {"attributes": attrs},
                              reason or f"Added {kind} label '{label}' ({lang})")


def remove_label(conn: Connection, actor: dict, concept_id, label: str, lang: str, expected_version: int) -> dict:
    c = core.load_object(conn, actor, concept_id, write=True)
    field = f"alt_{lang}"
    cur = c["attributes"].get(field) or []
    new = [l for l in cur if fold(l) != fold(label)]
    if new == cur:
        raise ApiError(404, "not_found", f"'{label}' is not a {lang} synonym of {c['stable_id']}.")
    return core.update_object(conn, actor, c["id"], expected_version, {"attributes": {field: new}},
                              f"Removed synonym '{label}' ({lang})")


def merge_preview(conn: Connection, actor: dict, survivor_id, absorbed_id) -> dict:
    s = core.load_object(conn, actor, survivor_id)
    a = core.load_object(conn, actor, absorbed_id)
    if s["type_key"] != "concept" or a["type_key"] != "concept":
        raise ApiError(422, "not_a_concept", "Only concepts can be merged.")
    if s["id"] == a["id"]:
        raise ApiError(422, "self_merge", "Choose two different concepts.")
    if s["project_id"] != a["project_id"]:
        raise ApiError(422, "cross_project", "Concepts must be in the same project.")
    affected = rows(conn, f"""select l.id, l.type_key, lt.label, x.id as other_id, x.stable_id as other_stable_id,
                                     x.title as other_title, x.type_key as other_type,
                                     case when l.source_id=:a then 'out' else 'in' end as direction
                              from design_link l join link_type lt on lt.key=l.type_key
                              join design_object x on x.id = case when l.source_id=:a then l.target_id else l.source_id end
                              where (l.source_id=:a or l.target_id=:a) and l.retired_at is null and {core.visible_sql('x')}
                              order by x.stable_id""", a=a["id"], u=actor["id"])
    labels = [l for l in labels_of(a)]
    return {"survivor": {"id": str(s["id"]), "stable_id": s["stable_id"], "title": s["title"]},
            "absorbed": {"id": str(a["id"]), "stable_id": a["stable_id"], "title": a["title"]},
            "labels_moved": labels, "links_moved": affected,
            "redirect": f"{a['stable_id']} → {s['stable_id']} (old ID and its revisions stay readable)"}


def merge(conn: Connection, actor: dict, survivor_id, absorbed_id, reason: str) -> dict:
    if not reason.strip():
        raise ApiError(422, "reason_required", "Say why these concepts are the same.")
    pv = merge_preview(conn, actor, survivor_id, absorbed_id)
    s = core.load_object(conn, actor, survivor_id, write=True)
    a = core.load_object(conn, actor, absorbed_id, write=True)
    # labels: absorbed preferred labels become synonyms of the survivor
    sa = s["attributes"]
    new = {}
    for lang in ("en", "nl"):
        alts = list(sa.get(f"alt_{lang}") or [])
        existing = {fold(l["label"]) for l in labels_of(s) if l["lang"] == lang}
        for lab in labels_of(a):
            if lab["lang"] == lang and fold(lab["label"]) not in existing:
                alts.append(lab["label"])
                existing.add(fold(lab["label"]))
        new[f"alt_{lang}"] = alts
    new["merged_from"] = list(dict.fromkeys((sa.get("merged_from") or []) + [a["stable_id"]]))
    s = core.update_object(conn, actor, s["id"], s["lock_version"], {"attributes": new},
                           f"Merged {a['stable_id']} into {s['stable_id']}: {reason}")
    moved = 0
    for l in pv["links_moved"]:
        full = rows(conn, f"select {core.LINK_COLS} from design_link l where l.id=:i", i=l["id"])[0]
        src = s["id"] if full["source_id"] == a["id"] else full["source_id"]
        dst = s["id"] if full["target_id"] == a["id"] else full["target_id"]
        core.retire_link(conn, actor, full["id"], f"Moved to {s['stable_id']} by merge")
        if src == dst or scalar(conn, """select 1 from design_link where type_key=:t and source_id=:s and target_id=:d
                                         and retired_at is null""", t=full["type_key"], s=src, d=dst):
            continue
        core.create_link(conn, actor, full["type_key"], src, dst, full["confidence"], full["rationale"],
                         reason=f"Moved from {a['stable_id']} by merge")
        moved += 1
    a = core.load_object(conn, actor, a["id"], write=True)
    a = core.update_object(conn, actor, a["id"], a["lock_version"], {"attributes": {"redirect_to": s["stable_id"]}},
                           f"Merged into {s['stable_id']}: {reason}")
    core.retire_object(conn, actor, a["id"], a["lock_version"], f"Merged into {s['stable_id']}")
    return {"survivor": pv["survivor"], "absorbed": pv["absorbed"], "links_moved": moved,
            "labels_added": [l["label"] for l in pv["labels_moved"]]}


def resolve(conn: Connection, actor: dict, project_id, stable_id: str) -> dict:
    """Follow redirects from a (possibly merged) concept ID to the live concept."""
    core.load_project(conn, actor, project_id)
    hops, cur = [], stable_id
    for _ in range(10):
        c = rows(conn, f"select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.stable_id=:s",
                 p=project_id, s=cur)
        if not c:
            raise ApiError(404, "not_found", f"No concept {cur}.")
        c = c[0]
        hops.append(c["stable_id"])
        if c["retired_at"] and c["attributes"].get("redirect_to"):
            cur = c["attributes"]["redirect_to"]
            continue
        return {"requested": stable_id, "resolved": c["stable_id"], "id": str(c["id"]), "hops": hops,
                "retired": bool(c["retired_at"])}
    raise ApiError(508, "redirect_loop", "Redirect chain too long.")
