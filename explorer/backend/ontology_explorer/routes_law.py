"""HTTP API for Dutch and European law (docs/LAW.md)."""
from __future__ import annotations

from datetime import date

from fastapi import APIRouter, Query
from pydantic import BaseModel, Field

from . import core
from .core import ApiError
from .db import scalar, tx
from .law import bwb, importer, project_source, query, refs, rules
from .routes_lab import A

router = APIRouter()


@router.get("/api/law/status")
def law_status():
    return query.status() | {"rules": len(rules.index())}


@router.get("/api/law/laws")
def law_list(q: str = ""):
    return {"laws": query.laws(q)}


@router.get("/api/law/contents")
def law_contents(law: str, on: str | None = None):
    return query.contents(law, on)


@router.get("/api/law/article")
def law_article(ref: str, on: str | None = None, known_on: str | None = None, place: int | None = None):
    a = query.article(ref, on, known_on, place)
    return a | {"rules": rules.for_article(a["law"]["id"], a["number"])}


@router.get("/api/law/history")
def law_history(ref: str):
    return query.history(ref)


@router.get("/api/law/diff")
def law_diff(ref: str, a: str, b: str):
    return query.diff(ref, a, b)


@router.get("/api/law/search")
def law_search(q: str, on: str | None = None, law: str | None = None, limit: int = Query(30, ge=1, le=100)):
    return query.search(q, on, law, limit)


@router.get("/api/law/decisions")
def law_decisions(ref: str, limit: int = Query(50, ge=1, le=200)):
    return query.decisions(ref, limit)


@router.get("/api/law/decision")
def law_decision(ecli: str):
    return query.decision(ecli)


@router.get("/api/law/find")
def law_find(q: str):
    """Look a Dutch law up in the official index, for laws that are not loaded yet."""
    if refs.LAW_ID.match(q.strip().upper()):
        return {"results": [{"id": q.strip().upper(), "title": q.strip().upper(), "type": ""}]}
    return {"results": [{"id": r["identifier"], "title": r.get("title", ""), "type": r.get("type", "")}
                        for r in bwb.find_by_title(q, date.today().isoformat())]}


class CheckIn(BaseModel):
    items: list[dict] = Field(max_length=500)


@router.post("/api/law/check")
def law_check(body: CheckIn):
    return query.check(body.items)


class AddIn(BaseModel):
    law: str


@router.post("/api/law/laws")
def law_add(body: AddIn, handle: str = A):
    with tx() as conn:
        if scalar(conn, "select simulated from app_user where id=:i", i=core.get_actor(conn, handle)["id"]):
            raise ApiError(403, "practice_only", "A practice persona cannot add laws. Go back to your own work first.")
    return importer.add(body.law)


class AttachIn(BaseModel):
    ref: str
    on: str | None = None


@router.post("/api/projects/{pid}/law-source")
def law_attach(pid: str, body: AttachIn, handle: str = A):
    with tx() as conn:
        return project_source.attach(conn, core.get_actor(conn, handle), pid, body.ref, body.on)
