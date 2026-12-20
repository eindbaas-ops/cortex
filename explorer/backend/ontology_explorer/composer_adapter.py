"""Composer → Explorer adapter (contract composer.selection/v1).

Composer owns writing. Explorer only receives a selected passage as a *draft* research question that
carries a source reference (manuscript ID, selection range and source revision) back to the original.
No live Composer is contacted; the contract is exercised with fixtures in tests and the seed.
Receiving the same selection twice (same manuscript, range, revision) returns the existing draft.
"""
from __future__ import annotations

from sqlalchemy.engine import Connection

from .core import ApiError, add_source_ref, create_object, load_object, load_project
from .db import row

CONTRACT = "composer.selection/v1"


def receive_selection(conn: Connection, actor: dict, project_id, payload: dict) -> dict:
    if payload.get("schema") != CONTRACT:
        raise ApiError(422, "unsupported_contract", f"Expected schema '{CONTRACT}'.")
    for k in ("workspace", "manuscript_id", "revision", "selection"):
        if k not in payload:
            raise ApiError(422, "invalid_selection", f"Missing '{k}'.")
    sel = payload["selection"]
    if not isinstance(sel, dict) or not isinstance(sel.get("text"), str) or not sel["text"].strip():
        raise ApiError(422, "invalid_selection", "selection.text is required.")
    if not isinstance(payload["revision"], int) or payload["revision"] < 1:
        raise ApiError(422, "invalid_selection", "revision must be a positive integer.")
    p = load_project(conn, actor, project_id, write=True)
    ext = f"{payload['manuscript_id']}#{sel.get('start', 0)}-{sel.get('end', len(sel['text']))}"
    existing = row(conn, """select o.id from source_ref s join design_object o on o.id=s.object_id
                            where o.project_id=:p and s.system='composer' and s.external_id=:e and s.version=:v""",
                   p=p["id"], e=ext, v=str(payload["revision"]))
    if existing:
        return {"object": load_object(conn, actor, existing["id"]), "created": False}
    text = sel["text"].strip()
    o = create_object(conn, actor, p["id"], "question", payload.get("title") or (text[:80] + ("…" if len(text) > 80 else "")),
                      {"passage": text, "illustrative": bool(payload.get("illustrative", False))},
                      status="draft", reason="Received from Composer as a draft")
    add_source_ref(conn, actor, o["id"], {"system": "composer", "workspace": str(payload["workspace"]), "external_id": ext,
                                          "version": str(payload["revision"]), "url": payload.get("url", ""),
                                          "note": "Original words stay in Composer; this is a copy for design work."})
    return {"object": load_object(conn, actor, o["id"]), "created": True}
