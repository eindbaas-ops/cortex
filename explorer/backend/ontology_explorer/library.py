"""Model library: a registry of versioned models in every project, a portfolio catalogue, and agent exports.

A model is a design object of type 'library_model' (stable ID MOD-nnn), so it has revisions, ownership,
permissions and typed links like everything else:
- 'model_depends_on' links models to models (acyclic), 'models' links a model to the objects it describes,
  including the requirements it serves;
- authored and imported models keep their original source text verbatim in `original_source`;
- generated models are rebuilt from live entities on refresh; a refresh that changes nothing makes no revision;
- approvals are append-only rows (model_approval) pinned to a revision and a content hash;
- diagram geometry lives in model_layout and never creates a revision.
"""
from __future__ import annotations

import difflib
import hashlib
import json

from sqlalchemy.engine import Connection

from . import core
from . import flows
from . import model_formats as F
from . import model_imports as I
from .core import ApiError
from .db import execute, jsonb, row, rows, scalar

DRAWN = ["mermaid_flow", "json_graph", "drawio", "plantuml"]
KINDS = {
    "er": {"label": "Entity-relationship diagram", "category": "technical", "priority": 1,
           "formats": ["mermaid_er", "sql_ddl", "json_graph", "generated", "drawio", "plantuml"]},
    "pg_schema": {"label": "PostgreSQL schema", "category": "technical", "priority": 1, "formats": ["sql_ddl", "generated"]},
    "process": {"label": "Process flow", "category": "operational", "priority": 2, "formats": DRAWN + ["bpmn_xml", "generated"]},
    "decision_tree": {"label": "Decision tree", "category": "operational", "priority": 2, "formats": DRAWN + ["bpmn_xml", "generated"]},
    "architecture": {"label": "Software architecture", "category": "architectural", "priority": 3, "formats": DRAWN + ["generated"]},
    "ontology": {"label": "Ontology", "category": "semantic", "priority": 4, "formats": ["json_graph", "rdf_turtle", "generated"]},
    "taxonomy": {"label": "Taxonomy", "category": "semantic", "priority": 4, "formats": ["json_graph", "rdf_turtle", "generated"]},
    "traceability": {"label": "Requirements traceability", "category": "technical", "priority": 5, "formats": ["generated"]},
    "n8n_workflow": {"label": "n8n workflow", "category": "operational", "priority": 6, "formats": ["n8n_json"]},
    "agent_workflow": {"label": "Agent workflow", "category": "operational", "priority": 6, "formats": DRAWN},
    "capability_map": {"label": "Capability map", "category": "strategic", "priority": 7, "formats": ["json_graph", "generated"]},
    "strategy_map": {"label": "Strategy map", "category": "strategic", "priority": 7, "formats": DRAWN + ["generated"]},
    "api_contract": {"label": "API contract", "category": "technical", "priority": 7, "formats": ["openapi_json", "openapi_yaml"]},
    "data_schema": {"label": "JSON Schema", "category": "technical", "priority": 7, "formats": ["json_schema"]},
}
CATEGORIES = {"architectural": "Architectural", "strategic": "Strategic", "operational": "Operational", "semantic": "Semantic", "technical": "Technical"}
# the kind a file becomes when the person importing it does not choose one
KIND_FOR_FORMAT = {"sql_ddl": "pg_schema", "mermaid_er": "er", "mermaid_flow": "process", "n8n_json": "n8n_workflow", "openapi_json": "api_contract",
                   "openapi_yaml": "api_contract", "json_graph": "ontology", "drawio": "process", "plantuml": "architecture", "bpmn_xml": "process",
                   "rdf_turtle": "ontology", "json_schema": "data_schema"}
FORMAT_LABELS = {"sql_ddl": "PostgreSQL DDL", "mermaid_er": "Mermaid ER", "mermaid_flow": "Mermaid flowchart", "json_graph": "JSON graph", "drawio": "draw.io",
                 "plantuml": "PlantUML", "bpmn_xml": "BPMN 2.0", "rdf_turtle": "RDF Turtle", "n8n_json": "n8n JSON", "openapi_json": "OpenAPI JSON",
                 "openapi_yaml": "OpenAPI YAML", "json_schema": "JSON Schema", "generated": "generated"}


PERSPECTIVES = {
    "er": ["diagram", "table", "mermaid_er", "sql_ddl", "json"],
    "pg_schema": ["diagram", "table", "sql_ddl", "mermaid_er", "json"],
    "process": ["diagram", "steps", "table", "mermaid_flow", "json"],
    "decision_tree": ["diagram", "steps", "table", "mermaid_flow", "json"],
    "architecture": ["diagram", "matrix", "table", "mermaid_flow", "json"],
    "ontology": ["diagram", "matrix", "table", "owl", "json"],
    "taxonomy": ["tree", "diagram", "table", "skos", "json"],
    "traceability": ["matrix", "diagram", "table", "json"],
    "n8n_workflow": ["diagram", "steps", "table", "original", "json"],
    "agent_workflow": ["diagram", "steps", "table", "mermaid_flow", "json"],
    "capability_map": ["tree", "diagram", "table", "json"],
    "strategy_map": ["diagram", "matrix", "table", "mermaid_flow", "json"],
    "api_contract": ["diagram", "table", "original", "json"],
    "data_schema": ["diagram", "table", "original", "json"],
}
GENERATORS = {
    "er": "Tables and columns in this project (has column, needs data)",
    "pg_schema": "Latest schema catalogue snapshot",
    "process": "Processes and flows, their steps and hand-overs",
    "decision_tree": "Policies, approval steps and thresholds",
    "architecture": "Services, skills, models and data they read or write",
    "ontology": "Real-world objects and their relations, or the kinds of record in this project",
    "taxonomy": "Concepts and broader/related links",
    "capability_map": "Flow groups and the flows in them",
    "strategy_map": "Objectives, what serves them, rules and open questions",
    "traceability": "Features, stories, requirements, criteria, tests and implementations",
}


def sha(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def canonical(st: dict) -> str:
    return json.dumps(st, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def content_hash(attrs: dict) -> str:
    return sha(canonical(attrs.get("structure") or {}) + "\n" + (attrs.get("source_text") or ""))


# ---------------------------------------------------------------- generation from live entities

def _objs(conn, actor, pid, types):
    return rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.retired_at is null
                          and o.type_key = any(:t) and {core.visible_sql('o')} order by o.stable_id""", p=pid, t=list(types), u=actor["id"])


def _links(conn, pid, types, ids):
    return rows(conn, """select l.id, l.type_key, l.source_id, l.target_id, l.confidence, lt.label from design_link l
                         join link_type lt on lt.key=l.type_key where l.project_id=:p and l.retired_at is null
                         and l.type_key = any(:t) and l.source_id = any(:i) and l.target_id = any(:i)""", p=pid, t=list(types), i=list(ids))


def generate(conn: Connection, actor: dict, project_id, kind: str, generator: dict | None = None) -> dict:
    p = core.load_project(conn, actor, project_id)
    pid = p["id"]
    st = F.empty()
    if kind == "er":
        tabs = _objs(conn, actor, pid, ["db_table"])
        cols = _objs(conn, actor, pid, ["db_column"])
        ids = {o["id"] for o in tabs + cols}
        lk = _links(conn, pid, ["has_column"], ids)
        colmap = {c["id"]: c for c in cols}
        for t in tabs:
            mine = [colmap[l["target_id"]] for l in lk if l["source_id"] == t["id"] and l["target_id"] in colmap]
            st["nodes"].append({"id": t["stable_id"], "kind": "entity", "label": t["attributes"].get("table_name") or t["title"],
                                "attrs": {"schema": t["attributes"].get("schema_name", ""), "object_id": str(t["id"]),
                                          "columns": [{"name": c["attributes"].get("logical_id", c["title"]).split(".")[-1],
                                                       "type": c["attributes"].get("data_type", ""), "nullable": c["attributes"].get("nullable", True),
                                                       "object_id": str(c["id"]), "stable_id": c["stable_id"]} for c in mine]}})
        reqs = _objs(conn, actor, pid, ["requirement"])
        nd = _links(conn, pid, ["needs_data"], {o["id"] for o in reqs} | ids)
        tab_of = {l["target_id"]: l["source_id"] for l in lk}
        tid = {t["id"]: t["stable_id"] for t in tabs}
        for r in reqs:
            hits = [l for l in nd if l["source_id"] == r["id"]]
            if hits:
                st["nodes"].append({"id": r["stable_id"], "kind": "requirement", "label": r["title"], "attrs": {"object_id": str(r["id"])}})
                for l in hits:
                    tgt = tid.get(l["target_id"]) or tid.get(tab_of.get(l["target_id"]))
                    if tgt:
                        col = colmap.get(l["target_id"])
                        st["edges"].append({"id": str(l["id"]), "source": r["stable_id"], "target": tgt, "kind": "needs_data",
                                            "label": "needs " + (col["attributes"].get("logical_id", "").split(".")[-1] if col else "table"), "attrs": {}})
    elif kind == "pg_schema":
        snap = row(conn, """select s.id, s.label, s.content, s.origin, s.created_at from catalog_snapshot s join catalog_source c on c.id=s.source_id
                            where c.workspace_id=:w order by s.created_at desc limit 1""", w=p["workspace_id"])
        if (generator or {}).get("snapshot_id"):
            snap = row(conn, """select s.id, s.label, s.content, s.origin, s.created_at from catalog_snapshot s join catalog_source c on c.id=s.source_id
                                where c.workspace_id=:w and s.id=cast(:i as uuid)""", w=p["workspace_id"], i=generator["snapshot_id"])
        if not snap:
            raise ApiError(422, "no_snapshot", "This workspace has no schema catalogue snapshot to generate from.")
        st = from_snapshot(snap["content"])
        st["attrs"] = {"snapshot": str(snap["id"]), "snapshot_label": snap["label"], "origin": snap["origin"]}
    elif kind == "process":
        _generate_process(conn, actor, pid, st, (generator or {}).get("flow"))
    elif kind == "capability_map":
        c = _flows(conn, actor, pid)
        for g in c["groups"]:
            st["nodes"].append({"id": g["stable_id"], "kind": "capability", "label": g["title"],
                                "attrs": {"object_id": str(g["id"]), "definition": g["attributes"].get("definition", "")}})
        for fid, (o, f) in sorted(c["flows"].items(), key=lambda x: x[1][0]["stable_id"]):
            st["nodes"].append({"id": o["stable_id"], "kind": "flow", "label": o["title"],
                                "attrs": {"object_id": str(o["id"]), "status": o["status"], "steps": len(f["steps"]), "actor": f["actor"]}})
            g = c["group_of"].get(fid)
            if g:
                st["edges"].append({"id": f"{o['stable_id']}:group", "source": o["stable_id"], "target": g["stable_id"], "kind": "broader", "label": "part of", "attrs": {}})
        if not c["groups"]:
            raise ApiError(422, "nothing_to_generate", "No flows that are grouped under a concept in this project.")
    elif kind == "strategy_map":
        os_ = _objs(conn, actor, pid, ["objective", "stakeholder", "feature", "requirement", "decision", "question"])
        by = {o["id"]: o for o in os_}
        lk = _links(conn, pid, ["derives_from", "requested_by", "satisfies", "informs"], by)
        aims = [o for o in os_ if o["type_key"] == "objective"]
        if not aims:
            raise ApiError(422, "nothing_to_generate", "No objectives in this project. Add one, and link what serves it with 'derives from'.")
        used = {o["id"] for o in aims} | {x for l in lk for x in (l["source_id"], l["target_id"])}
        for o in os_:
            if o["id"] in used:
                st["nodes"].append({"id": o["stable_id"], "kind": o["type_key"], "label": o["title"], "group": o["type_key"],
                                    "attrs": {"object_id": str(o["id"]), "status": o["status"]}})
        for l in lk:
            st["edges"].append({"id": str(l["id"]), "source": by[l["source_id"]]["stable_id"], "target": by[l["target_id"]]["stable_id"],
                                "kind": l["type_key"], "label": l["label"], "attrs": {"style": "dotted" if l["confidence"] == "inferred" else "solid"}})
        st["groups"] = [{"id": g, "label": g} for g in sorted({n["group"] for n in st["nodes"]})]
    elif kind == "decision_tree":
        pols = _objs(conn, actor, pid, ["policy"])
        aprs = _objs(conn, actor, pid, ["approval", "role", "evidence_req"])
        ids = {o["id"] for o in pols + aprs}
        lk = _links(conn, pid, ["governs", "requires_approval_from", "requires_evidence"], ids)
        by = {o["id"]: o for o in pols + aprs}
        for pol in pols:
            lim = pol["attributes"].get("threshold_eur")
            q = f"{pol['stable_id']}:q"
            st["nodes"].append({"id": pol["stable_id"], "kind": "terminal", "label": pol["title"], "attrs": {"object_id": str(pol["id"])}})
            st["nodes"].append({"id": q, "kind": "decision", "label": f"Amount ≤ €{lim:,.0f}?" if lim else "Which approval applies?", "attrs": {}})
            st["edges"].append({"id": f"{q}:in", "source": pol["stable_id"], "target": q, "kind": "flow", "label": "", "attrs": {}})
            for l in [l for l in lk if l["source_id"] == pol["id"] and l["type_key"] == "governs"]:
                a = by[l["target_id"]]
                if a["type_key"] != "approval":
                    continue
                st["nodes"].append({"id": a["stable_id"], "kind": "process", "label": a["title"], "attrs": {"object_id": str(a["id"])}})
                yes = a["attributes"].get("limit_eur") is not None
                st["edges"].append({"id": f"{q}:{a['stable_id']}", "source": q, "target": a["stable_id"], "kind": "flow",
                                    "label": "yes" if yes else "no", "attrs": {}})
                for l2 in [x for x in lk if x["source_id"] == a["id"] and x["type_key"] == "requires_approval_from"]:
                    r = by[l2["target_id"]]
                    if not any(n["id"] == r["stable_id"] for n in st["nodes"]):
                        st["nodes"].append({"id": r["stable_id"], "kind": "terminal", "label": r["title"], "attrs": {"object_id": str(r["id"])}})
                    st["edges"].append({"id": str(l2["id"]), "source": a["stable_id"], "target": r["stable_id"], "kind": "flow",
                                        "label": "approved by", "attrs": {}})
            ev = [by[l["target_id"]] for l in lk if l["source_id"] == pol["id"] and l["type_key"] == "requires_evidence"]
            if ev:
                eid = f"{pol['stable_id']}:evidence"
                st["nodes"].append({"id": eid, "kind": "data", "label": "Evidence: " + "; ".join(e["title"] for e in ev), "attrs": {}})
                st["edges"].append({"id": f"{eid}:in", "source": q, "target": eid, "kind": "flow", "label": "always", "attrs": {"style": "dotted"}})
        if not pols:
            raise ApiError(422, "nothing_to_generate", "No policies in this project.")
    elif kind == "architecture":
        comps = _objs(conn, actor, pid, ["service", "skill", "model"])
        data = _objs(conn, actor, pid, ["db_table", "db_column"])
        ids = {o["id"] for o in comps + data}
        lk = _links(conn, pid, ["flows_to", "reads", "writes", "depends_on"], ids)
        used = {l["target_id"] for l in lk} | {l["source_id"] for l in lk}
        systems = sorted({c["attributes"].get("owning_system") or "unassigned" for c in comps})
        st["groups"] = [{"id": _gid(s), "label": s} for s in systems]
        for c in comps:
            st["nodes"].append({"id": c["stable_id"], "kind": c["type_key"], "label": c["title"], "group": _gid(c["attributes"].get("owning_system") or "unassigned"),
                                "attrs": {"object_id": str(c["id"]), "interface": c["attributes"].get("interface", "")}})
        for d in data:
            if d["id"] in used:
                st["nodes"].append({"id": d["stable_id"], "kind": "data", "label": d["attributes"].get("logical_id") or d["title"],
                                    "attrs": {"object_id": str(d["id"])}})
        names = {o["id"]: o["stable_id"] for o in comps + data}
        for l in lk:
            st["edges"].append({"id": str(l["id"]), "source": names[l["source_id"]], "target": names[l["target_id"]], "kind": l["type_key"],
                                "label": l["label"], "attrs": {"style": "dotted" if l["confidence"] == "inferred" else "solid"}})
        if not comps:
            raise ApiError(422, "nothing_to_generate", "No services, skills or models in this project.")
    elif kind == "taxonomy":
        # concepts that describe a flow, and the groups that only hold flows, belong on the process and capability maps
        c = _flows(conn, actor, pid)
        own = set(c["flows"]) | {g["id"] for g in c["groups"]}
        cs = [o for o in _objs(conn, actor, pid, ["concept"]) if o["id"] not in own]
        lk = _links(conn, pid, ["broader", "related"], {c["id"] for c in cs})
        names = {c["id"]: c["stable_id"] for c in cs}
        for c in cs:
            a = c["attributes"]
            st["nodes"].append({"id": c["stable_id"], "kind": "concept", "label": c["title"], "group": a.get("facet", "general"),
                                "attrs": {"object_id": str(c["id"]), "pref_en": a.get("pref_label_en"), "pref_nl": a.get("pref_label_nl"),
                                          "alt_en": a.get("alt_en") or [], "alt_nl": a.get("alt_nl") or [], "definition": a.get("definition", ""),
                                          "facet": a.get("facet", "general"), "top_concept": bool(a.get("top_concept"))}})
        st["groups"] = [{"id": f, "label": f.replace("_", " ")} for f in sorted({c["attributes"].get("facet", "general") for c in cs})]
        for l in lk:
            st["edges"].append({"id": str(l["id"]), "source": names[l["source_id"]], "target": names[l["target_id"]], "kind": l["type_key"],
                                "label": "broader" if l["type_key"] == "broader" else "related", "attrs": {}})
        if not cs:
            raise ApiError(422, "nothing_to_generate", "No vocabulary concepts in this project.")
    elif kind == "ontology":
        types = ["building", "supplier", "work_order", "policy", "role", "approval", "evidence_req", "objective", "stakeholder", "process"]
        os_ = _objs(conn, actor, pid, types)
        rels = ["part_of", "owns", "stewards", "located_in", "supplied_by", "requires_approval_from", "requires_evidence", "governs",
                "requested_by", "affects", "classified_as"]
        concepts = _objs(conn, actor, pid, ["concept"])
        ids = {o["id"] for o in os_ + concepts}
        lk = _links(conn, pid, rels, ids)
        used_c = {l["target_id"] for l in lk if l["type_key"] == "classified_as"}
        names = {o["id"]: o["stable_id"] for o in os_ + concepts}
        for o in os_:
            st["nodes"].append({"id": o["stable_id"], "kind": o["type_key"], "label": o["title"], "group": o["type_key"], "attrs": {"object_id": str(o["id"])}})
        for c in concepts:
            if c["id"] in used_c:
                st["nodes"].append({"id": c["stable_id"], "kind": "concept", "label": c["title"], "group": "concept", "attrs": {"object_id": str(c["id"])}})
        present = {n["id"] for n in st["nodes"]}
        for l in lk:
            if names[l["source_id"]] in present and names[l["target_id"]] in present:
                st["edges"].append({"id": str(l["id"]), "source": names[l["source_id"]], "target": names[l["target_id"]], "kind": l["type_key"],
                                    "label": l["label"], "attrs": {"style": "dotted" if l["confidence"] == "inferred" else "solid"}})
        st["groups"] = [{"id": g, "label": g.replace("_", " ")} for g in sorted({n.get("group") for n in st["nodes"]})]
        if not os_:
            # no buildings, roles or work orders here: describe the kinds of record this project uses and how they connect
            labels = {t["key"]: t["label"] for t in rows(conn, "select key, label from object_type")}
            vis = core.visible_sql("o")
            for t in rows(conn, f"""select o.type_key, count(*) as n from design_object o where o.project_id=:p and o.retired_at is null
                                    and o.type_key <> 'library_model' and {vis} group by 1 order by 1""", p=pid, u=actor["id"]):
                st["nodes"].append({"id": t["type_key"], "kind": "class", "label": labels.get(t["type_key"], t["type_key"]), "attrs": {"records": t["n"]}})
            for l in rows(conn, f"""select l.type_key, lt.label, o.type_key as s, d.type_key as t, count(*) as n from design_link l
                                    join link_type lt on lt.key=l.type_key join design_object o on o.id=l.source_id join design_object d on d.id=l.target_id
                                    where l.project_id=:p and l.retired_at is null and o.retired_at is null and d.retired_at is null
                                    and o.type_key <> 'library_model' and d.type_key <> 'library_model' and {vis} and {core.visible_sql('d')}
                                    group by 1,2,3,4 order by 3,1,4""", p=pid, u=actor["id"]):
                st["edges"].append({"id": f"{l['s']}:{l['type_key']}:{l['t']}", "source": l["s"], "target": l["t"], "kind": l["type_key"],
                                    "label": l["label"], "attrs": {"records": l["n"]}})
            if not st["nodes"]:
                raise ApiError(422, "nothing_to_generate", "This project has no records yet.")
    elif kind == "traceability":
        types = ["objective", "stakeholder", "feature", "story", "requirement", "criterion", "test", "service", "skill", "decision",
                 "db_column", "db_table", "source", "policy"]
        os_ = _objs(conn, actor, pid, types)
        rels = ["part_of", "derives_from", "demonstrates", "verifies", "implements", "satisfies", "needs_data", "cites", "requested_by"]
        lk = _links(conn, pid, rels, {o["id"] for o in os_})
        used = {l["source_id"] for l in lk} | {l["target_id"] for l in lk}
        names = {o["id"]: o["stable_id"] for o in os_}
        for o in os_:
            if o["id"] in used:
                st["nodes"].append({"id": o["stable_id"], "kind": o["type_key"], "label": o["title"], "group": o["type_key"],
                                    "attrs": {"object_id": str(o["id"]), "status": o["status"]}})
        for l in lk:
            st["edges"].append({"id": str(l["id"]), "source": names[l["source_id"]], "target": names[l["target_id"]], "kind": l["type_key"],
                                "label": l["label"], "attrs": {}})
        if not st["nodes"]:
            raise ApiError(422, "nothing_to_generate", "No traced requirements in this project.")
    else:
        raise ApiError(422, "not_generatable", f"{KINDS.get(kind, {}).get('label', kind)} models are authored or imported, not generated.")
    return F.normalise(st) | ({"attrs": st["attrs"]} if st.get("attrs") else {})


def _flows(conn, actor, pid) -> dict:
    objs = _objs(conn, actor, pid, ["process", "feature", "concept"])
    lk = rows(conn, """select l.id, l.type_key, l.source_id, l.target_id, l.confidence, l.rationale from design_link l where l.project_id=:p
                       and l.retired_at is null and l.type_key = any(:t) order by l.created_at, l.id""",
              p=pid, t=["classified_as", "broader", "related", "depends_on", "flows_to"])
    return flows.collect(objs, lk) | {"links": lk}


def _generate_process(conn, actor, pid, st: dict, only: str | None) -> None:
    c = _flows(conn, actor, pid)
    if not c["flows"]:
        raise ApiError(422, "nothing_to_generate", "No flows in this project: no process with steps, feature with a scope, or concept written as 'Starts with: … Steps: …'.")
    procs = [(o, f) for o, f in c["flows"].values() if o["type_key"] == "process" and f["steps"]]
    if only:
        hit = next(((o, f) for o, f in c["flows"].values() if o["stable_id"] == only), None)
        if not hit:
            raise ApiError(422, "nothing_to_generate", f"{only} is not a flow in this project any more.")
        detailed = [hit]
    else:
        detailed = procs
    if detailed:
        for o, f in sorted(detailed, key=lambda x: x[0]["stable_id"]):
            _steps(conn, actor, pid, st, o, f)
        return
    for g in c["groups"]:
        st["groups"].append({"id": g["stable_id"], "label": g["title"]})
    for fid, (o, f) in sorted(c["flows"].items(), key=lambda x: x[1][0]["stable_id"]):
        g = c["group_of"].get(fid)
        st["nodes"].append({"id": o["stable_id"], "kind": "process", "label": o["title"], **({"group": g["stable_id"]} if g else {}),
                            "attrs": {"object_id": str(o["id"]), "status": o["status"], "steps": f["steps"], "actor": f["actor"],
                                      "starts_with": f["start"], "ends_with": f["end"]}})
    sid = {i: o["stable_id"] for i, (o, _) in c["flows"].items()}
    for l in c["links"]:
        a, b = sid.get(l["source_id"]), sid.get(l["target_id"])
        if not a or not b or l["type_key"] not in ("related", "depends_on", "flows_to"):
            continue
        attrs = {"rationale": l["rationale"], "style": "dotted" if l["confidence"] == "inferred" else "solid"}
        if l["type_key"] == "depends_on":  # the flow depended on comes first
            a, b, label, knd = b, a, "is needed by", "needed_by"
        elif l["type_key"] == "flows_to" or flows.is_handover(l["rationale"]):
            label, knd = "hands over to", "handover"
        else:
            label, knd, attrs["style"] = "is related to", "related", "dotted"
        st["edges"].append({"id": str(l["id"]), "source": a, "target": b, "kind": knd, "label": label, "attrs": attrs})


def _steps(conn, actor, pid, st: dict, o: dict, f: dict) -> None:
    g, oid = o["stable_id"], str(o["id"])
    st["groups"].append({"id": g, "label": o["title"] + (f" · {f['actor']}" if f["actor"] else "")})
    prev = f"{g}:start"
    st["nodes"].append({"id": prev, "kind": "terminal", "label": f["start"] or "Start", "group": g, "attrs": {}})
    for i, s in enumerate(f["inputs"], 1):
        st["nodes"].append({"id": f"{g}:in{i}", "kind": "io", "label": s, "group": g, "attrs": {}})
        st["edges"].append({"id": f"{g}:ein{i}", "source": f"{g}:in{i}", "target": prev, "kind": "flow", "label": "input", "attrs": {"style": "dotted"}})
    for i, s in enumerate(f["steps"], 1):
        nid = f"{g}:{i}"
        knd = "decision" if s.strip().endswith("?") else "process"
        st["nodes"].append({"id": nid, "kind": knd, "label": s, "group": g, "attrs": {"object_id": oid}})
        st["edges"].append({"id": f"{g}:e{i}", "source": prev, "target": nid, "kind": "flow", "label": "", "attrs": {}})
        prev = nid
    st["nodes"].append({"id": f"{g}:end", "kind": "terminal", "label": f["end"] or "End", "group": g, "attrs": {}})
    st["edges"].append({"id": f"{g}:eend", "source": prev, "target": f"{g}:end", "kind": "flow", "label": "", "attrs": {}})
    for i, s in enumerate(f["outputs"], 1):
        st["nodes"].append({"id": f"{g}:out{i}", "kind": "io", "label": s, "group": g, "attrs": {}})
        st["edges"].append({"id": f"{g}:eout{i}", "source": f"{g}:end", "target": f"{g}:out{i}", "kind": "flow", "label": "output", "attrs": {"style": "dotted"}})
    for r_ in rows(conn, f"""select r.stable_id, r.title, r.id, r.status from design_link l join design_object r on r.id=l.source_id
                             where l.target_id=:o and l.type_key='derives_from' and r.type_key='requirement' and l.retired_at is null
                             and r.retired_at is null and {core.visible_sql('r')} order by r.stable_id""", o=o["id"], u=actor["id"]):
        st["nodes"].append({"id": r_["stable_id"], "kind": "preparation", "label": r_["title"], "group": g, "attrs": {"object_id": str(r_["id"]), "status": r_["status"]}})
        st["edges"].append({"id": f"{g}:{r_['stable_id']}", "source": r_["stable_id"], "target": f"{g}:start", "kind": "flow", "label": "rule",
                            "attrs": {"style": "dotted"}})


def _gid(s):
    return F._slug(s.lower())


def from_snapshot(content: dict) -> dict:
    st = F.empty()
    fks = []
    for sch in content.get("schemas", []):
        for t in sch.get("tables", []):
            cols = [{"name": c["name"], "type": c.get("type", ""), "nullable": c.get("nullable", True),
                     "pk": c["name"] in (t.get("primary_key") or [])} for c in sorted(t.get("columns", []), key=lambda c: c.get("position", 0))]
            st["nodes"].append({"id": t["name"], "kind": "entity", "label": t["name"], "attrs": {"schema": sch["name"], "columns": cols}})
            for fk in t.get("foreign_keys", []) or []:
                fks.append((t["name"], fk))
    known = {n["id"] for n in st["nodes"]}
    for i, (t, fk) in enumerate(fks, 1):
        ref = (fk.get("references_table") or fk.get("ref_table") or "").split(".")[-1]
        if ref in known:
            st["edges"].append({"id": f"fk{i}", "source": t, "target": ref, "kind": "fk",
                                "label": ", ".join(fk.get("columns") or []) + " → " + ", ".join(fk.get("references_columns") or fk.get("ref_columns") or []),
                                "attrs": {"from_columns": fk.get("columns") or [], "to_columns": fk.get("references_columns") or fk.get("ref_columns") or []}})
    return F.normalise(st)


# ---------------------------------------------------------------- registry operations

def _source_for(fmt: str, st: dict, kind: str) -> str:
    if fmt in F.GENERATORS:
        return F.GENERATORS[fmt](st)
    if fmt == "generated":
        if kind in ("er", "pg_schema"):
            return F.to_sql(st) if kind == "pg_schema" else F.to_mermaid_er(st)
        if kind in ("process", "decision_tree", "architecture", "agent_workflow", "strategy_map"):
            return F.to_mermaid_flow(st)
        if kind == "taxonomy":
            return F.to_skos(st)
        return F.to_json_graph(st)
    return ""


def create(conn: Connection, actor: dict, project_id, kind: str, title: str, origin: str, fmt: str | None = None,
           source_text: str | None = None, source_file: str = "", generator: dict | None = None, owner: str = "",
           provenance: str = "", describes: list[str] | None = None, reason: str = "") -> dict:
    if kind not in KINDS:
        raise ApiError(422, "unknown_kind", f"Unknown model kind '{kind}'.")
    p = core.load_project(conn, actor, project_id, write=True)
    if origin == "generated":
        st = generate(conn, actor, p["id"], kind, generator)
        fmt = "generated"
        text = _source_for("generated", st, kind)
        original = None
    else:
        if not source_text or not source_text.strip():
            raise ApiError(422, "no_source", "Provide the model's source text.")
        try:
            fmt = fmt or I.detect(source_file, source_text)
        except F.FormatError as e:
            raise ApiError(422, "unrecognised", str(e))
        if fmt not in KINDS[kind]["formats"]:
            raise ApiError(422, "format_mismatch", f"{KINDS[kind]['label']} accepts {', '.join(FORMAT_LABELS[f] for f in KINDS[kind]['formats'] if f != 'generated')}; "
                                                   f"this is {FORMAT_LABELS.get(fmt, fmt)}.")
        st = parse(fmt, source_text)
        text = source_text
        original = source_text
    attrs = {"kind": kind, "format": fmt, "origin": origin, "structure": st, "source_text": text, "lifecycle": "draft",
             "provenance": provenance or {"generated": f"Generated from {GENERATORS.get(kind, 'live entities')}",
                                          "authored": "Authored in Explorer", "imported": f"Imported from {source_file or 'file'}"}[origin]}
    if original is not None:
        attrs["source_file"] = source_file or ""
        attrs["source_sha256"] = sha(original)
    if generator:
        attrs["generator"] = generator
    o = core.create_object(conn, actor, p["id"], "library_model", title.strip() or KINDS[kind]["label"], attrs, status="open",
                           owner_label=owner, reason=reason or f"Model created ({origin})")
    if original is not None:
        execute(conn, """insert into source_ref(object_id, system, external_id, version, note) values (:o,'explorer',:e,:v,:n)""",
                o=o["id"], e=source_file or o["stable_id"], v=attrs["source_sha256"][:12], n="Original source file, kept verbatim in revision 1")
    for sid in describes or []:
        t = core.find_by_stable_id(conn, actor, p["id"], sid)
        if t:
            core.create_link(conn, actor, "models", o["id"], t["id"], reason="Model describes")
    return detail(conn, actor, o["id"])


def parse(fmt: str, text: str) -> dict:
    if fmt not in F.PARSERS:
        raise ApiError(422, "unknown_format", f"Unknown format {fmt}.")
    try:
        return F.PARSERS[fmt](text)
    except F.FormatError as e:
        raise ApiError(422, "parse_error", f"{e}" + (f" (line {e.line})" if e.line else ""), {"line": e.line})


def load_model(conn, actor, model_id, write=False):
    o = core.load_object(conn, actor, model_id, write=write)
    if o["type_key"] != "library_model":
        raise ApiError(422, "not_a_model", "Not a library model.")
    return o


def approvals(conn, oid):
    return rows(conn, """select a.revision_no, a.content_sha256, a.reason, a.approved_at, u.handle as approved_by
                         from model_approval a left join app_user u on u.id=a.approved_by where a.object_id=:o
                         order by a.revision_no desc""", o=oid)


def status_of(o, apps) -> str:
    """Approval belongs to one exact revision. A later revision that only changes the title or provenance still says
    the same thing (same content hash), so it stays approved; any change in content does not."""
    if o["attributes"].get("lifecycle") == "superseded":
        return "superseded"
    if apps and (apps[0]["revision_no"] == o["revision_no"] or apps[0]["content_sha256"] == content_hash(o["attributes"])):
        return "approved"
    if apps:
        return "changed since approval"
    return o["attributes"].get("lifecycle") or "draft"


def detail(conn, actor, model_id) -> dict:
    o = load_model(conn, actor, model_id)
    d = core.object_detail(conn, actor, o["id"])
    apps = approvals(conn, o["id"])
    a = o["attributes"]
    first = row(conn, "select attributes from object_revision where object_id=:o and revision_no=1", o=o["id"])
    deps = []
    for l in d["links"]:
        if l["type_key"] != "model_depends_on":
            continue
        t = row(conn, f"select {core.OBJECT_COLS} from design_object o where o.id=cast(:i as uuid)", i=str(l["other_id"]))
        ts = status_of(t, approvals(conn, t["id"]))
        deps.append({**l, "model_status": ts, "revision_no": t["revision_no"], "changed_since": l["direction"] == "out" and t["updated_at"] > o["updated_at"]})
    desc = [l for l in d["links"] if l["type_key"] == "models"]
    layouts = {r["perspective"]: r["positions"] for r in rows(conn, "select perspective, positions from model_layout where object_id=:o", o=o["id"])}
    st = a.get("structure") or F.empty()
    perspectives = {}
    k = a.get("kind")
    for pv in PERSPECTIVES.get(k, ["diagram", "table", "json"]):
        try:
            perspectives[pv] = render(pv, st, a)
        except Exception as e:  # a perspective that cannot be produced says so
            perspectives[pv] = {"error": str(e)}
    may_edit = core.role_in(conn, actor, o["workspace_id"]) in ("owner", "editor")
    return {**o, "kind": k, "can_edit": may_edit, "can_approve": core.may_approve(conn, actor, o["workspace_id"]),
            "format_label": FORMAT_LABELS.get(a.get("format"), a.get("format")), "category": KINDS.get(k, {}).get("category"),
            "editable_copy": a.get("origin") == "generated" or a.get("format") not in F.ROUND_TRIP, "kind_label": KINDS.get(k, {}).get("label", k), "status_label": status_of(o, apps), "approvals": apps,
            "dependencies": deps, "describes": desc, "revisions": d["revisions"], "source_refs": d["source_refs"],
            "original_source": (first or {}).get("attributes", {}).get("source_text") if a.get("origin") != "generated" else None,
            "layouts": layouts, "perspectives": perspectives, "editable": {
                "structure": a.get("format") in F.ROUND_TRIP,
                "source": a.get("format") in F.PARSERS, "refresh": a.get("origin") == "generated"},
            "content_sha256": content_hash(a)}


def render(pv: str, st: dict, a: dict):
    if pv in ("diagram", "tree"):
        return {"structure": st}
    if pv == "table":
        return {"nodes": st["nodes"], "edges": st["edges"]}
    if pv == "steps":
        order, seen = [], set()
        incoming = {e["target"] for e in st["edges"]}
        starts = [n["id"] for n in st["nodes"] if n["id"] not in incoming] or [n["id"] for n in st["nodes"][:1]]
        nmap = {n["id"]: n for n in st["nodes"]}
        q = list(starts)
        while q:
            n = q.pop(0)
            if n in seen:
                continue
            seen.add(n)
            outs = [e for e in st["edges"] if e["source"] == n]
            order.append({"id": n, "label": nmap[n]["label"], "kind": nmap[n]["kind"],
                          "next": [{"to": nmap[e["target"]]["label"], "when": e["label"]} for e in outs]})
            q += [e["target"] for e in outs]
        return {"steps": order}
    if pv == "matrix":
        return F.matrix(st)
    if pv == "mermaid_er":
        return {"text": F.to_mermaid_er(st), "format": "mermaid"}
    if pv == "sql_ddl":
        return {"text": a.get("source_text") if a.get("format") == "sql_ddl" else F.to_sql(st), "format": "sql"}
    if pv == "mermaid_flow":
        return {"text": a.get("source_text") if a.get("format") == "mermaid_flow" else F.to_mermaid_flow(st), "format": "mermaid"}
    if pv == "skos":
        return {"text": F.to_skos(st), "format": "turtle"}
    if pv == "original":
        return {"text": a.get("source_text", ""), "format": a.get("format")}
    if pv == "owl":
        return {"text": I.to_owl(st), "format": "turtle"}
    if pv == "json":
        return {"text": F.to_json_graph(st), "format": "json"}
    raise ValueError(f"unknown perspective {pv}")


def update_source(conn, actor, model_id, expected_version: int, text: str, reason: str) -> dict:
    o = load_model(conn, actor, model_id, write=True)
    fmt = o["attributes"].get("format")
    if fmt not in F.PARSERS:
        raise ApiError(422, "not_editable", "This model's source is generated; refresh it instead.")
    st = parse(fmt, text)
    core.update_object(conn, actor, o["id"], expected_version, {"attributes": {"source_text": text, "structure": st}},
                       reason or "Edited source")
    return detail(conn, actor, o["id"])


def update_structure(conn, actor, model_id, expected_version: int, structure: dict, reason: str) -> dict:
    o = load_model(conn, actor, model_id, write=True)
    fmt = o["attributes"].get("format")
    if fmt not in F.ROUND_TRIP:
        raise ApiError(422, "not_editable", {"generated": "Generated models follow their entities: edit the entities, then refresh.",
                                             "n8n_json": "n8n workflows are edited in n8n; Explorer keeps the file and its diagram.",
                                             "openapi_json": "API contracts are edited as source; the diagram is derived."}.get(
                                                 fmt, f"{FORMAT_LABELS.get(fmt, fmt)} files are edited in their own tool. Make an editable copy to draw on it here."))
    try:
        st = F.normalise(structure)
    except F.FormatError as e:
        raise ApiError(422, "invalid_structure", str(e))
    if structure.get("attrs"):
        st["attrs"] = structure["attrs"]
    text = F.GENERATORS[fmt](st)
    try:
        lost = F.differences(st, F.PARSERS[fmt](text))  # the regenerated source must say the same thing
    except F.FormatError as e:
        raise ApiError(422, "round_trip_failed", f"Could not write this structure as {FORMAT_LABELS[fmt]}: {e}")
    if lost:
        raise ApiError(422, "round_trip_failed", f"{FORMAT_LABELS[fmt]} cannot hold this without losing: {'; '.join(lost[:5])}. Nothing was saved.")
    core.update_object(conn, actor, o["id"], expected_version, {"attributes": {"structure": st, "source_text": text}},
                       reason or "Edited visually")
    return detail(conn, actor, o["id"])


def refresh(conn, actor, model_id) -> dict:
    o = load_model(conn, actor, model_id, write=True)
    a = o["attributes"]
    if a.get("origin") != "generated":
        raise ApiError(422, "not_generated", "Only generated models refresh from entities.")
    st = generate(conn, actor, o["project_id"], a["kind"], a.get("generator"))
    text = _source_for("generated", st, a["kind"])
    changed = canonical(st) != canonical(a.get("structure") or {})
    if changed:
        core.update_object(conn, actor, o["id"], o["lock_version"], {"attributes": {"structure": st, "source_text": text}},
                           "Refreshed from live entities")
    return {"changed": changed, **detail(conn, actor, o["id"])}


def save_layout(conn, actor, model_id, perspective: str, positions: dict) -> dict:
    o = load_model(conn, actor, model_id, write=True)
    clean = {str(k): {"x": float(v["x"]), "y": float(v["y"])} for k, v in (positions or {}).items() if isinstance(v, dict)}
    execute(conn, """insert into model_layout(object_id, perspective, positions, updated_by) values (:o,:p,cast(:pos as jsonb),:u)
                     on conflict (object_id, perspective) do update set positions=excluded.positions, updated_by=excluded.updated_by, updated_at=now()""",
            o=o["id"], p=perspective, pos=jsonb(clean), u=actor["id"])
    return {"saved": len(clean)}


def approve(conn, actor, model_id, expected_revision: int, reason: str) -> dict:
    o = load_model(conn, actor, model_id, write=True)
    core.require_approver(conn, actor, o["workspace_id"])
    if not reason.strip():
        raise ApiError(422, "reason_required", "Say why this version is approved.")
    if expected_revision != o["revision_no"]:
        raise ApiError(409, "stale_review", f"{o['stable_id']} is at revision {o['revision_no']}; you reviewed {expected_revision}.")
    if scalar(conn, "select 1 from model_approval where object_id=:o and revision_no=:r", o=o["id"], r=o["revision_no"]):
        raise ApiError(409, "already_approved", f"Revision {o['revision_no']} is already approved.")
    h = content_hash(o["attributes"])
    execute(conn, """insert into model_approval(object_id, revision_no, content_sha256, reason, approved_by) values (:o,:r,:h,:re,:u)""",
            o=o["id"], r=o["revision_no"], h=h, re=reason, u=actor["id"])
    core.audit(conn, actor, o["workspace_id"], o["project_id"], "approve", "object", o["id"],
               f"Approved {o['stable_id']} revision {o['revision_no']}", reason)
    return detail(conn, actor, o["id"])


def list_project(conn, actor, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    ms = rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='library_model'
                        and o.retired_at is null and {core.visible_sql('o')} order by o.stable_id""", p=p["id"], u=actor["id"])
    out = [_summary(conn, m, p) for m in ms]
    have = {(m["attributes"].get("kind"), (m["attributes"].get("generator") or {}).get("flow")) for m in ms if m["attributes"].get("origin") == "generated"}
    available = []
    for k, v in GENERATORS.items():
        g = {"kind": k, "label": KINDS[k]["label"], "category": KINDS[k]["category"], "from": v, "exists": (k, None) in have}
        try:
            st = generate(conn, actor, p["id"], k)
            g |= {"applies": bool(st["nodes"]), "nodes": len(st["nodes"]), "edges": len(st["edges"]),
                  **({} if st["nodes"] else {"reason": "Nothing in this project to draw it from."})}
        except ApiError as e:
            g |= {"applies": False, "reason": e.message}
        # a database snapshot belongs to the workspace: offer it everywhere, create it unasked only where the project has tables
        g["own"] = g["applies"] and (k != "pg_schema" or bool(scalar(
            conn, "select 1 from design_object where project_id=:p and type_key='db_table' and retired_at is null limit 1", p=p["id"])))
        available.append(g)
    fl = [{"id": o["stable_id"], "title": o["title"], "steps": len(f["steps"]), "exists": ("process", o["stable_id"]) in have}
          for o, f in _flows(conn, actor, p["id"])["flows"].values() if f["steps"]]
    return {"models": out, "kinds": [{"key": k, **v} for k, v in KINDS.items()], "generators": available, "flows": sorted(fl, key=lambda x: x["id"])}


def generate_missing(conn, actor, project_id) -> dict:
    """Create every generated model that applies and does not exist yet. All arrive as drafts."""
    p = core.load_project(conn, actor, project_id, write=True)
    made = []
    for g in list_project(conn, actor, p["id"])["generators"]:
        if g["own"] and not g["exists"]:
            m = create(conn, actor, p["id"], g["kind"], g["label"], "generated")
            made.append({"id": str(m["id"]), "stable_id": m["stable_id"], "kind": g["kind"], "title": m["title"]})
    return {"created": made}


def editable_copy(conn, actor, model_id) -> dict:
    """An authored model with the same structure, to draw on. The original is untouched and the copy depends on it."""
    o = load_model(conn, actor, model_id, write=True)
    a, k = o["attributes"], o["attributes"]["kind"]
    st = json.loads(json.dumps(a.get("structure") or F.empty()))
    new_id: dict = {}
    for n in st["nodes"]:
        n["attrs"].pop("object_id", None)
        base = cand = F._slug(n["id"])
        k_ = 2
        while cand in new_id.values():
            cand, k_ = f"{base}_{k_}", k_ + 1
        new_id[n["id"]], n["id"] = cand, cand
        if n.get("group"):
            n["group"] = F._slug(n["group"])
    for g in st["groups"]:
        g["id"] = F._slug(g["id"])
    for e in st["edges"]:
        e["source"], e["target"] = new_id[e["source"]], new_id[e["target"]]
    options = [f for f in ("sql_ddl", "mermaid_er", "mermaid_flow", "json_graph") if f in KINDS[k]["formats"]]
    for fmt in options:
        try:
            text = F.GENERATORS[fmt](st)
            if not F.differences(st, F.PARSERS[fmt](text)):
                break
        except F.FormatError:
            continue
    else:
        raise ApiError(422, "no_editable_format", f"{KINDS[k]['label']} models cannot be drawn by hand: "
                       + ("edit the records they come from." if a.get("origin") == "generated" else "edit the source instead."))
    m = create(conn, actor, o["project_id"], k, f"{o['title']} (edited)"[:300], "authored", fmt, text, "", None, o["owner_label"],
               f"Copied from {o['stable_id']} revision {o['revision_no']} to edit by hand", None, f"Editable copy of {o['stable_id']}")
    core.create_link(conn, actor, "model_depends_on", m["id"], o["id"], reason="Editable copy")
    return detail(conn, actor, m["id"])


def compare(conn, actor, model_id, a_no: int, b_no: int) -> dict:
    o = load_model(conn, actor, model_id)
    out = {}
    for key, n in (("from", a_no), ("to", b_no)):
        r_ = row(conn, """select r.revision_no, r.title, r.attributes, r.reason, r.created_at, u.handle as actor from object_revision r
                          left join app_user u on u.id=r.actor_id where r.object_id=:o and r.revision_no=:n""", o=o["id"], n=n)
        if not r_:
            raise ApiError(404, "not_found", f"{o['stable_id']} has no revision {n}.")
        out[key] = r_
    x, y = out["from"]["attributes"], out["to"]["attributes"]
    sx, sy = x.get("source_text") or "", y.get("source_text") or ""
    lines = list(difflib.unified_diff(sx.splitlines(), sy.splitlines(), f"revision {a_no}", f"revision {b_no}", lineterm="", n=2))
    return {"stable_id": o["stable_id"], **{k: {f: v[f] for f in ("revision_no", "title", "reason", "created_at", "actor")} for k, v in out.items()},
            "same_content": content_hash(x) == content_hash(y), "structure": F.diff(x.get("structure") or {}, y.get("structure") or {}),
            "source_diff": "\n".join(lines[:2000]), "source_diff_cut": len(lines) > 2000}


def _summary(conn, m, p):
    apps = approvals(conn, m["id"])
    a = m["attributes"]
    st = a.get("structure") or {}
    deps = rows(conn, """select d.stable_id, d.updated_at from design_link l join design_object d on d.id=l.target_id where l.source_id=:m
                         and l.type_key='model_depends_on' and l.retired_at is null""", m=m["id"])
    reqs = rows(conn, """select d.stable_id from design_link l join design_object d on d.id=l.target_id where l.source_id=:m
                         and l.type_key='models' and l.retired_at is null and d.type_key='requirement'""", m=m["id"])
    return {"id": str(m["id"]), "stable_id": m["stable_id"], "title": m["title"], "kind": a.get("kind"),
            "kind_label": KINDS.get(a.get("kind"), {}).get("label"), "format": a.get("format"), "origin": a.get("origin"),
            "revision_no": m["revision_no"], "status": status_of(m, apps), "approved_revision": apps[0]["revision_no"] if apps else None,
            "category": KINDS.get(a.get("kind"), {}).get("category"), "format_label": FORMAT_LABELS.get(a.get("format"), a.get("format")),
            "source_file": a.get("source_file", ""), "dependency_changed": [d["stable_id"] for d in deps if d["updated_at"] > m["updated_at"]],
            "owner": m["owner_label"], "provenance": a.get("provenance"), "nodes": len(st.get("nodes") or []),
            "edges": len(st.get("edges") or []), "dependencies": [d["stable_id"] for d in deps],
            "requirements": [r["stable_id"] for r in reqs], "updated_at": m["updated_at"],
            "project_id": str(p["id"]), "project_key": p["key"], "project_name": p["name"], "workspace_name": p.get("workspace_name")}


def catalogue(conn, actor, kind: str | None = None, q: str | None = None, approved_only: bool = False) -> list[dict]:
    """Portfolio-wide: every model in every project the actor can read, plus schema snapshots."""
    out = []
    for p in rows(conn, """select p.*, w.name as workspace_name from project p join workspace w on w.id=p.workspace_id
                           join membership m on m.workspace_id=p.workspace_id and m.user_id=:u where not p.archived
                           order by w.name, p.name""", u=actor["id"]):
        for m in rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='library_model'
                                and o.retired_at is null and {core.visible_sql('o')} order by o.stable_id""", p=p["id"], u=actor["id"]):
            s = _summary(conn, m, p)
            if kind and s["kind"] != kind:
                continue
            if q and q.lower() not in (s["title"] + " " + s["stable_id"] + " " + (s["kind_label"] or "")).lower():
                continue
            if approved_only and not s["approved_revision"]:
                continue
            out.append(s)
    if not approved_only and (not kind or kind == "pg_schema"):
        for snap in rows(conn, """select s.id, s.label, s.origin, s.created_at, c.name as source_name, w.name as workspace_name
                                  from catalog_snapshot s join catalog_source c on c.id=s.source_id join workspace w on w.id=c.workspace_id
                                  join membership m on m.workspace_id=c.workspace_id and m.user_id=:u order by s.created_at desc""", u=actor["id"]):
            if q and q.lower() not in (snap["label"] + " " + snap["source_name"]).lower():
                continue
            out.append({"id": str(snap["id"]), "stable_id": "snapshot", "title": f"{snap['source_name']}: {snap['label']}",
                        "kind": "pg_schema", "kind_label": "Schema catalogue snapshot", "category": "technical", "format": "catalog", "origin": snap["origin"],
                        "status": "observed" if snap["origin"] == "observed" else snap["origin"], "workspace_name": snap["workspace_name"],
                        "updated_at": snap["created_at"], "snapshot": True})
    return out


def coverage(conn, actor) -> list[dict]:
    """Which categories of model each project has, so a gap is visible."""
    out = []
    ms = [m for m in catalogue(conn, actor) if not m.get("snapshot")]
    for p in rows(conn, """select p.id, p.key, p.name, w.name as workspace_name, w.is_example from project p join workspace w on w.id=p.workspace_id
                           join membership m on m.workspace_id=p.workspace_id and m.user_id=:u where not p.archived order by w.is_example, w.name, p.name""", u=actor["id"]):
        mine = [m for m in ms if m["project_id"] == str(p["id"])]
        out.append({"id": str(p["id"]), "key": p["key"], "name": p["name"], "workspace": p["workspace_name"], "example": p["is_example"],
                    "total": len(mine), "approved": sum(1 for m in mine if m["approved_revision"]),
                    "categories": {c: sum(1 for m in mine if m["category"] == c) for c in CATEGORIES}})
    return out


def agent_export(conn, actor, model_id, revision: int | None = None) -> dict:
    """explorer.model/v1: an approved, versioned model in machine-readable form."""
    o = load_model(conn, actor, model_id)
    apps = approvals(conn, o["id"])
    if not apps:
        raise ApiError(404, "not_approved", f"{o['stable_id']} has no approved revision.")
    app = next((x for x in apps if x["revision_no"] == int(revision)), None) if revision else apps[0]
    if not app:
        raise ApiError(404, "not_approved", f"Revision {revision} of {o['stable_id']} is not approved.")
    rev = row(conn, "select title, attributes from object_revision where object_id=:o and revision_no=:r", o=o["id"], r=app["revision_no"])
    a = rev["attributes"]
    if content_hash(a) != app["content_sha256"]:
        raise ApiError(500, "integrity", "Stored revision does not match its approval hash.")
    p = core.load_project(conn, actor, o["project_id"])
    deps = rows(conn, """select d.stable_id from design_link l join design_object d on d.id=l.target_id where l.source_id=:m
                         and l.type_key='model_depends_on' and l.retired_at is null order by 1""", m=o["id"])
    desc = rows(conn, f"""select d.stable_id, d.type_key, d.title from design_link l join design_object d on d.id=l.target_id where l.source_id=:m
                          and l.type_key='models' and l.retired_at is null and {core.visible_sql('d')} order by 1""", m=o["id"], u=actor["id"])
    return {"schema": "explorer.model/v1", "project": p["key"], "id": o["stable_id"], "kind": a.get("kind"), "title": rev["title"],
            "revision": app["revision_no"], "latest_revision": o["revision_no"],
            "approval": {"approved_by": app["approved_by"], "approved_at": app["approved_at"], "reason": app["reason"],
                         "content_sha256": app["content_sha256"]},
            "owner": o["owner_label"], "provenance": a.get("provenance"), "origin": a.get("origin"),
            "dependencies": [d["stable_id"] for d in deps],
            "describes": [{"id": d["stable_id"], "type": d["type_key"], "title": d["title"]} for d in desc],
            "structure": a.get("structure"), "source": {"format": a.get("format"), "text": a.get("source_text")}}


def agent_specs(conn, actor, project_id) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    return rows(conn, """select b.id, b.version_no, b.label, b.approved_at, b.content_sha256, f.stable_id as feature
                         from baseline b join design_object f on f.id=b.feature_id where b.project_id=:p
                         order by f.stable_id, b.version_no""", p=p["id"])


# ---------------------------------------------------------------- end-to-end trace of one requirement

def _norm_title(t: str) -> str:
    import re
    return re.sub(r"[^a-z0-9]+", " ", (t or "").lower()).strip()


def trace_chain(conn, actor, project_id, stable_id: str) -> dict:
    """Follow one requirement to its source, data, test and approved specification, using existing links only.

    Every step is a link between objects that already exist, so nothing is copied; a duplicate check lists other
    objects in the project with the same normalised title, which would mean the trace was built on a copy."""
    p = core.load_project(conn, actor, project_id)
    req = core.find_by_stable_id(conn, actor, p["id"], stable_id)
    if not req:
        raise ApiError(404, "not_found", f"{stable_id} not found, or not permitted.")
    vis = core.visible_sql("x")

    def linked(direction: str, type_key: str, of_id) -> list[dict]:
        me, other = ("source_id", "target_id") if direction == "out" else ("target_id", "source_id")
        return rows(conn, f"""select x.id, x.stable_id, x.title, x.type_key, x.attributes from design_link l
                              join design_object x on x.id = l.{other}
                              where l.{me} = :o and l.type_key = :t and l.retired_at is null and x.retired_at is null and {vis}
                              order by x.stable_id""", o=of_id, t=type_key, u=actor["id"])
    sources = linked("out", "cites", req["id"])
    columns = linked("out", "needs_data", req["id"])
    tables = []
    for c in columns:
        tables += [t for t in linked("in", "has_column", c["id"]) if t["stable_id"] not in {x["stable_id"] for x in tables}]
    criteria = linked("in", "demonstrates", req["id"])
    tests = []
    for c in criteria:
        tests += linked("in", "verifies", c["id"])
    implementers = linked("in", "implements", req["id"])
    models = linked("in", "models", req["id"])
    baselines = rows(conn, """select b.id, b.version_no, b.label, b.approved_at, b.content_sha256, f.stable_id as feature,
                              bo.revision_no from baseline_object bo join baseline b on b.id = bo.baseline_id
                              join design_object f on f.id = b.feature_id where bo.object_id = :o
                              order by b.approved_at desc""", o=req["id"])
    current = bool(baselines) and baselines[0]["revision_no"] == req["revision_no"]
    chain_ids = [req["id"]] + [x["id"] for x in sources + columns + tables + criteria + tests]
    dups = []
    for o in rows(conn, f"""select o.id, o.stable_id, o.title, o.type_key from design_object o where o.id = any(cast(:i as uuid[]))""",
                  i=[str(x) for x in chain_ids]):
        same = rows(conn, f"""select x.stable_id, x.title from design_object x where x.project_id = :p and x.id <> :o
                              and x.type_key = :t and x.retired_at is null and {vis}""", p=p["id"], o=o["id"], t=o["type_key"], u=actor["id"])
        twins = [s["stable_id"] for s in same if _norm_title(s["title"]) == _norm_title(o["title"])]
        if twins:
            dups.append({"object": o["stable_id"], "same_title_as": twins})

    def brief(xs):
        return [{"id": str(x["id"]), "stable_id": x["stable_id"], "title": x["title"], "type": x["type_key"]} for x in xs]
    checks = [
        {"step": "source", "label": "Cites an approved source", "passed": any(s["attributes"].get("lifecycle") == "approved" for s in sources),
         "detail": ", ".join(s["stable_id"] for s in sources) or "Link the requirement to the source it comes from (cites)."},
        {"step": "data", "label": "Names the data it needs", "passed": bool(columns),
         "detail": ", ".join(c["stable_id"] for c in columns) or "Link the schema column it depends on (needs)."},
        {"step": "test", "label": "Has a test through an acceptance criterion", "passed": bool(tests),
         "detail": ", ".join(t["stable_id"] for t in tests) or "Add a criterion that demonstrates it and a test that verifies that."},
        {"step": "spec", "label": "Is in an approved specification at its current revision", "passed": current,
         "detail": (f"{baselines[0]['feature']} {baselines[0]['label']} holds revision {baselines[0]['revision_no']}; "
                    f"the requirement is at revision {req['revision_no']}.") if baselines else "Not in any approved baseline yet."},
        {"step": "no_copies", "label": "Uses the existing objects, no copies", "passed": not dups,
         "detail": "; ".join(f"{d['object']} has the same title as {', '.join(d['same_title_as'])}" for d in dups) or "No duplicates."},
    ]
    return {"requirement": brief([req])[0] | {"revision_no": req["revision_no"]}, "sources": brief(sources),
            "columns": brief(columns), "tables": brief(tables), "criteria": brief(criteria), "tests": brief(tests),
            "implemented_by": brief(implementers), "models": brief(models),
            "baselines": [{k: (str(v) if k == "id" else v) for k, v in b.items()} for b in baselines],
            "checks": checks, "passed": sum(c["passed"] for c in checks), "total": len(checks)}
