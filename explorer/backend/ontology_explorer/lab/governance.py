"""Access governance: matrix review against real grants, and a server-side permission probe.

The probe acts as each member identity and tries to reach every restricted record it is not granted through
eight surfaces. Any appearance of the record's ID or text in a response counts as a leak.
"""
from __future__ import annotations

import json

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import jsonb, row, rows
from . import exercises

SURFACES = ["direct read", "search", "autocomplete", "graph", "neighbours", "snippets", "export", "cached results", "agent (MCP)"]


def members(conn, workspace_id):
    return rows(conn, """select u.id, u.handle, u.display_name, u.kind, u.simulated, u.role_label, m.role from membership m
                         join app_user u on u.id=m.user_id where m.workspace_id=:w order by u.kind, u.handle""", w=workspace_id)


def actual_grants(conn, project_id):
    return rows(conn, """select u.handle, o.stable_id from object_grant g join app_user u on u.id=g.user_id
                         join design_object o on o.id=g.object_id where o.project_id=:p and g.revoked_at is null
                         and o.type_key='source' order by 1, 2""", p=project_id)


def access_review(conn: Connection, actor: dict, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    mem = members(conn, p["workspace_id"])
    restricted = {r["stable_id"] for r in rows(conn, """select stable_id from design_object where project_id=:p and type_key='source'
                                                         and visibility='restricted' and retired_at is null""", p=p["id"])}
    grants = actual_grants(conn, p["id"])
    arts = exercises.artefacts(conn, p["id"], "access_matrix")
    matrix = (arts[0]["attributes"].get("structured") or {}).get("rows", []) if arts else []
    in_matrix = {str(r.get("principal", "")).strip(): r for r in matrix}
    missing = [m["handle"] for m in mem if m["role"] != "owner" and m["handle"] not in in_matrix]
    disc = []
    for h, r in in_matrix.items():
        allowed = {x.strip() for x in str(r.get("allowed_sources", "")).replace(";", ",").split(",") if x.strip()}
        allowed_r = {x for x in allowed if x in restricted}
        actual = {g["stable_id"] for g in grants if g["handle"] == h}
        for x in sorted(actual - allowed_r):
            disc.append({"principal": h, "source": x, "kind": "excess",
                         "message": f"{h} can read {x} but the matrix does not allow it: revoke or update the matrix."})
        for x in sorted(allowed_r - actual):
            disc.append({"principal": h, "source": x, "kind": "missing",
                         "message": f"The matrix allows {h} to read {x} but there is no grant."})
    return {"members": mem, "restricted_sources": sorted(restricted), "grants": grants, "matrix_rows": len(matrix),
            "missing_principals": missing, "discrepancies": disc, "matrix": arts[0]["stable_id"] if arts else None,
            "note": "Local identities are simulated. This review is practice, not organisational sign-off."}


def _without_queries(v):
    """The question that was asked is echoed back in results; that echo is not a disclosure."""
    if isinstance(v, dict):
        return {k: _without_queries(x) for k, x in v.items() if k != "query"}
    if isinstance(v, list):
        return [_without_queries(x) for x in v]
    return v


def probe(conn: Connection, actor: dict, project_id) -> dict:
    from . import mcp, retrieval, sources as srcmod
    p = core.load_project(conn, actor, project_id)
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Only a workspace owner can run the permission probe.")
    mem = [m for m in members(conn, p["workspace_id"]) if m["role"] != "owner"]
    restricted = rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.visibility='restricted'
                                and o.retired_at is null order by o.stable_id""", p=p["id"])
    runs = rows(conn, "select id from retrieval_run where project_id=:p order by created_at desc limit 10", p=p["id"])
    results, leaks, checked = [], 0, 0
    for m in mem:
        who = {"id": m["id"], "handle": m["handle"], "display_name": m["display_name"]}
        for o in restricted:
            if core.can_read(conn, who, o):
                continue
            text = ""
            if o["type_key"] == "source":
                ps = srcmod.passages(conn, o["id"])
                text = ps[0]["body"][:60] if ps else ""
            needles = [o["stable_id"], str(o["id"])] + ([text[:40]] if len(text) >= 20 else [])

            def leaked(payload) -> bool:
                s = json.dumps(_without_queries(payload), default=str)
                return any(n and n in s for n in needles)
            per = {}

            def attempt(name, fn):
                nonlocal checked, leaks
                checked += 1
                try:
                    out = fn()
                    bad = leaked(out)
                except ApiError as e:
                    bad = e.status not in (403, 404)
                per[name] = "leak" if bad else "ok"
                if bad:
                    leaks += 1
            words = " ".join(o["title"].split()[:3])
            attempt("direct read", lambda: core.load_object(conn, who, o["id"]))
            attempt("search", lambda: core.search(conn, who, words, p["id"]))
            attempt("autocomplete", lambda: core.search(conn, who, o["stable_id"][:5], p["id"]))
            attempt("graph", lambda: core.project_graph(conn, who, p["id"]))
            nbr = row(conn, """select case when l.source_id=:o then l.target_id else l.source_id end as other from design_link l
                               join design_object x on x.id = case when l.source_id=:o then l.target_id else l.source_id end
                               where (l.source_id=:o or l.target_id=:o) and l.retired_at is null and x.visibility<>'restricted' limit 1""", o=o["id"])
            if nbr:
                attempt("neighbours", lambda: [core.neighbourhood(conn, who, nbr["other"], 2), core.object_detail(conn, who, nbr["other"])])
            attempt("snippets", lambda: retrieval.retrieve(conn, who, p["id"], text or words))
            attempt("export", lambda: srcmod.list_sources(conn, who, p["id"]))
            attempt("cached results", lambda: [retrieval.get_run(conn, who, r["id"]) for r in runs])
            attempt("agent (MCP)", lambda: mcp.call_tool(conn, who, "search", {"project": p["key"], "query": text or words}))
            results.append({"identity": m["handle"], "kind": m["kind"], "record": o["stable_id"], "surfaces": per})
    summary = {"checked": checked, "leaks": leaks, "identities": len(mem), "restricted_records": len(restricted),
               "surfaces": SURFACES}
    row(conn, """insert into lab_event(project_id, user_id, kind, payload) values (:p,:u,'probe',cast(:pl as jsonb)) returning id""",
        p=p["id"], u=actor["id"], pl=jsonb(summary | {"results": results}))
    return summary | {"results": results}


def latest_probe(conn, project_id):
    r = row(conn, "select payload, created_at from lab_event where project_id=:p and kind='probe' order by created_at desc limit 1", p=project_id)
    return (r["payload"] | {"at": r["created_at"]}) if r else None
