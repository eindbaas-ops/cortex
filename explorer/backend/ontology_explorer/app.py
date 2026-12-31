"""HTTP API (FastAPI) and static UI host. Binds to loopback through scripts/explorer."""
from __future__ import annotations

import os
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any, Literal

from fastapi import Depends, FastAPI, Header, Query, Request
from fastapi.encoders import jsonable_encoder
from fastapi.responses import FileResponse, JSONResponse, PlainTextResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from . import catalog, composer_adapter, core, evidence, github_preview, review, spec_export
from .config import settings
from .core import ApiError
from .db import row, rows, tx
from .registry import registry_json, sync_registry
from .routes_lab import router as lab_router
from .routes_law import router as law_router

@asynccontextmanager
async def lifespan(_app):
    from .seed import ensure_env
    ensure_env()
    with tx() as conn:
        sync_registry(conn)
    yield


app = FastAPI(title="Ontology Explorer API", version="0.2.0", lifespan=lifespan)


@app.exception_handler(ApiError)
async def api_error(_: Request, e: ApiError):
    return JSONResponse(status_code=e.status, content=jsonable_encoder({"error": {"code": e.code, "message": e.message, "detail": e.detail}}))


def actor_handle(x_explorer_actor: str | None = Header(default=None)) -> str:
    from .identity import resolve
    return resolve(x_explorer_actor)


def with_actor(handle: str = Depends(actor_handle)):
    return handle


# ---------------------------------------------------------------- request models

class ProjectIn(BaseModel):
    key: str
    name: str
    purpose: str = ""
    next_decision: str = ""


class ProjectPatch(BaseModel):
    name: str | None = None
    purpose: str | None = None
    next_decision: str | None = None


class ObjectIn(BaseModel):
    type_key: str
    title: str
    attributes: dict[str, Any] = Field(default_factory=dict)
    status: Literal["draft", "proposed", "open", "resolved", "retired"] = "draft"
    stable_id: str | None = None
    owner_label: str = ""
    visibility: Literal["project", "private"] = "project"
    reason: str = ""
    link: dict | None = None  # optional {type_key, to, direction: out|in} created in the same transaction
    position: dict | None = None


class ObjectPatch(BaseModel):
    expected_version: int
    title: str | None = None
    status: Literal["draft", "proposed", "open", "resolved"] | None = None
    attributes: dict[str, Any] | None = None
    owner_label: str | None = None
    visibility: Literal["project", "private"] | None = None
    reason: str = ""


class VersionIn(BaseModel):
    expected_version: int
    reason: str = ""


class LinkIn(BaseModel):
    type_key: str
    source_id: str
    target_id: str
    confidence: Literal["confirmed", "inferred"] = "confirmed"
    rationale: str = ""
    evidence_note: str = ""
    reason: str = ""


class LinkPatch(BaseModel):
    expected_version: int
    confidence: Literal["confirmed", "inferred"] | None = None
    rationale: str | None = None
    evidence_note: str | None = None
    reason: str = ""


class PositionsIn(BaseModel):
    view_key: str = "map"
    positions: list[dict]


class StateIn(BaseModel):
    last_view: str | None = None
    selected_id: str | None = None
    viewport: dict | None = None


class SavedViewIn(BaseModel):
    name: str
    view_key: str
    config: dict = Field(default_factory=dict)


class ApproveIn(BaseModel):
    reason: str
    expected_fingerprint: str
    label: str = ""


class SourceIn(BaseModel):
    name: str
    engine: Literal["postgresql", "sqlite", "snapshot"]
    database_name: str
    environment: str = "development"
    dsn_env: str | None = None
    owning_repo: str = ""
    description: str = ""
    dsn: str | None = None
    password: str | None = None


class LabelIn(BaseModel):
    label: str
    project_id: str | None = None


class SourceRefIn(BaseModel):
    system: str
    external_id: str
    workspace: str = ""
    version: str = ""
    url: str = ""
    note: str = ""


def run(handle: str, fn, *args, **kwargs):
    with tx() as conn:
        actor = core.get_actor(conn, handle)
        return fn(conn, actor, *args, **kwargs)


# ---------------------------------------------------------------- session

@app.get("/api/health")
def health():
    with tx() as conn:
        rev = rows(conn, "select version_num from alembic_version")
    return {"ok": True, "migration": [r["version_num"] for r in rev]}


@app.get("/api/session")
def session(handle: str = Depends(with_actor)):
    with tx() as conn:
        actor = core.get_actor(conn, handle)
        users = rows(conn, "select handle, display_name, kind, simulated, role_label from app_user order by simulated, kind, handle")
        if settings.owner:  # you, and the fictional practice personas; nobody else can be picked
            users = [u for u in users if u["handle"] == settings.owner or u["simulated"]]
        me = row(conn, "select simulated from app_user where handle=:h", h=handle)
    from . import llm, local_models
    from .writing import enabled as writing_enabled
    return {"actor": actor, "users": users, "product_name": settings.product_name, "owner": settings.owner or None,
            "practising": bool(me and me["simulated"]), "llm": llm.status(), "embed_model": local_models.embed_model(), "writing": writing_enabled(),
            # Pieces: only for the owner of this machine, never for a practice persona.
            "composer": settings.composer if settings.owner and not (me and me["simulated"]) else None,
            "integrations": settings.integrations(), "bind": "127.0.0.1"}


@app.get("/api/registry")
def registry():
    return registry_json()


@app.get("/api/home")
def home(handle: str = Depends(with_actor)):
    return {"workspaces": run(handle, core.list_workspaces)}


@app.get("/api/search")
def search(q: str, project: str | None = None, handle: str = Depends(with_actor)):
    return {"results": run(handle, core.search, q, project)}


# ---------------------------------------------------------------- projects

@app.post("/api/workspaces/{ws}/projects")
def create_project(ws: str, body: ProjectIn, handle: str = Depends(with_actor)):
    return run(handle, core.create_project, ws, body.key, body.name, body.purpose, body.next_decision)


@app.patch("/api/projects/{pid}")
def patch_project(pid: str, body: ProjectPatch, handle: str = Depends(with_actor)):
    return run(handle, core.update_project, pid, body.model_dump(exclude_none=True))


@app.get("/api/projects/{pid}/graph")
def graph(pid: str, view: str = "map", handle: str = Depends(with_actor)):
    return run(handle, core.project_graph, pid, view)


@app.put("/api/projects/{pid}/positions")
def positions(pid: str, body: PositionsIn, handle: str = Depends(with_actor)):
    return {"saved": run(handle, core.save_positions, pid, body.view_key, body.positions)}


@app.delete("/api/projects/{pid}/positions")
def clear_positions(pid: str, view: str = "map", handle: str = Depends(with_actor)):
    run(handle, core.unpin_positions, pid, view)
    return {"ok": True}


@app.get("/api/projects/{pid}/state")
def get_state(pid: str, handle: str = Depends(with_actor)):
    return run(handle, core.get_state, pid)


@app.put("/api/projects/{pid}/state")
def put_state(pid: str, body: StateIn, handle: str = Depends(with_actor)):
    return run(handle, core.put_state, pid, body.model_dump(exclude_unset=True))


@app.post("/api/projects/{pid}/seen")
def seen(pid: str, handle: str = Depends(with_actor)):
    run(handle, core.mark_seen, pid)
    return {"ok": True}


@app.get("/api/projects/{pid}/views")
def list_views(pid: str, handle: str = Depends(with_actor)):
    return {"views": run(handle, core.saved_views, pid)}


@app.post("/api/projects/{pid}/views")
def save_view(pid: str, body: SavedViewIn, handle: str = Depends(with_actor)):
    return run(handle, core.save_view, pid, body.name, body.view_key, body.config)


@app.delete("/api/projects/{pid}/views/{vid}")
def delete_view(pid: str, vid: str, handle: str = Depends(with_actor)):
    run(handle, core.delete_view, pid, vid)
    return {"ok": True}


@app.get("/api/projects/{pid}/history")
def history(pid: str, limit: int = 100, handle: str = Depends(with_actor)):
    def f(conn, actor):
        p = core.load_project(conn, actor, pid)
        hid = [str(x) for x in core.hidden_ids(conn, actor, p["workspace_id"])]
        return rows(conn, """select e.id, e.action, e.target_kind, e.target_id, e.summary, e.reason, e.created_at, u.handle as actor
                             from audit_event e left join app_user u on u.id=e.actor_id where e.project_id=:p
                             and not (e.target_id = any(cast(:hid as uuid[]))) and not exists (select 1 from design_link dl where dl.id = e.target_id and (dl.source_id = any(cast(:hid as uuid[])) or dl.target_id = any(cast(:hid as uuid[]))))
                             order by e.created_at desc, e.id desc limit :l""", p=pid, l=min(limit, 500), hid=hid)
    return {"events": run(handle, f)}


@app.get("/api/projects/{pid}/review")
def daily_review(pid: str, since: str | None = None, handle: str = Depends(with_actor)):
    return run(handle, review.daily_review, pid, since)


@app.get("/api/projects/{pid}/coverage")
def coverage(pid: str, handle: str = Depends(with_actor)):
    return run(handle, evidence.coverage, pid)


@app.get("/api/projects/{pid}/baselines")
def baselines(pid: str, handle: str = Depends(with_actor)):
    return {"baselines": run(handle, spec_export.list_baselines, pid)}


# ---------------------------------------------------------------- objects and links

@app.post("/api/projects/{pid}/objects")
def create_object(pid: str, body: ObjectIn, handle: str = Depends(with_actor)):
    def f(conn, actor):
        o = core.create_object(conn, actor, pid, body.type_key, body.title, body.attributes, body.status, body.stable_id,
                               owner_label=body.owner_label, visibility=body.visibility, reason=body.reason)
        link = None
        if body.link:
            src, dst = (o["id"], body.link["to"]) if body.link.get("direction", "out") == "out" else (body.link["to"], o["id"])
            link = core.create_link(conn, actor, body.link["type_key"], src, dst)
        if body.position:
            core.save_positions(conn, actor, pid, body.position.get("view_key", "map"),
                                [{"object_id": o["id"], "x": body.position["x"], "y": body.position["y"], "pinned": True}])
        return {"object": o, "link": link}
    return run(handle, f)


@app.get("/api/objects/{oid}")
def get_object(oid: str, handle: str = Depends(with_actor)):
    return run(handle, core.object_detail, oid)


@app.patch("/api/objects/{oid}")
def patch_object(oid: str, body: ObjectPatch, handle: str = Depends(with_actor)):
    changes = body.model_dump(exclude_none=True, exclude={"expected_version", "reason"})
    def f(conn, actor):
        core.update_object(conn, actor, oid, body.expected_version, changes, body.reason)
        return core.object_detail(conn, actor, oid)
    return run(handle, f)


@app.post("/api/objects/{oid}/retire")
def retire(oid: str, body: VersionIn, handle: str = Depends(with_actor)):
    return run(handle, core.retire_object, oid, body.expected_version, body.reason)


@app.post("/api/objects/{oid}/restore")
def restore(oid: str, handle: str = Depends(with_actor)):
    return run(handle, core.restore_object, oid)


@app.get("/api/objects/{oid}/neighbourhood")
def neighbourhood(oid: str, depth: int = 1, types: str | None = None, handle: str = Depends(with_actor)):
    return run(handle, core.neighbourhood, oid, depth, types.split(",") if types else None)


@app.get("/api/objects/{oid}/impact")
def object_impact(oid: str, handle: str = Depends(with_actor)):
    return run(handle, core.impact, oid)


@app.post("/api/objects/{oid}/source-refs")
def source_ref(oid: str, body: SourceRefIn, handle: str = Depends(with_actor)):
    def f(conn, actor):
        core.add_source_ref(conn, actor, oid, body.model_dump())
        return core.object_detail(conn, actor, oid)
    return run(handle, f)


@app.post("/api/links")
def create_link(body: LinkIn, handle: str = Depends(with_actor)):
    try:
        return run(handle, core.create_link, body.type_key, body.source_id, body.target_id, body.confidence, body.rationale,
                   body.evidence_note, body.reason)
    except ApiError as e:
        if e.code in ("link_not_permitted", "cardinality"):
            # a rejected edge is a learning event in the practice case (exercise 03); recorded in its own transaction
            try:
                with tx() as conn:
                    actor = core.get_actor(conn, handle)
                    src = core.load_object(conn, actor, body.source_id)
                    from .lab import exercises
                    p = core.load_project(conn, actor, src["project_id"])
                    if exercises.is_lab_project(conn, p):
                        exercises.record_event(conn, actor, p["id"], "invalid_edge",
                                               {"type": body.type_key, "code": e.code, "message": e.message})
            except ApiError:
                pass
        raise


@app.get("/api/links/{lid}")
def get_link(lid: str, handle: str = Depends(with_actor)):
    def f(conn, actor):
        l = core.load_link(conn, actor, lid)
        lt = rows(conn, "select * from link_type where key=:k", k=l["type_key"])[0]
        ends = {r["id"]: r for r in rows(conn, "select id, stable_id, title, type_key from design_object where id = any(:ids)",
                                         ids=[l["source_id"], l["target_id"]])}
        revs = rows(conn, """select r.revision_no, r.confidence, r.rationale, r.retired, r.reason, r.created_at, u.handle as actor
                             from link_revision r left join app_user u on u.id=r.actor_id where r.link_id=:l order by r.revision_no desc""", l=l["id"])
        bls = rows(conn, """select b.version_no, b.label, f.stable_id as feature from baseline_link bl join baseline b on b.id=bl.baseline_id
                            join design_object f on f.id=b.feature_id where bl.link_id=:l order by b.version_no""", l=l["id"])
        return l | {"link_type": lt, "source": ends[l["source_id"]], "target": ends[l["target_id"]], "revisions": revs, "baselines": bls,
                    "sentence": f"{ends[l['source_id']]['stable_id']} {lt['label']} {ends[l['target_id']]['stable_id']}",
                    "inverse_sentence": f"{ends[l['target_id']]['stable_id']} {lt['inverse_label']} {ends[l['source_id']]['stable_id']}"}
    return run(handle, f)


@app.patch("/api/links/{lid}")
def patch_link(lid: str, body: LinkPatch, handle: str = Depends(with_actor)):
    return run(handle, core.update_link, lid, body.expected_version, body.model_dump(exclude_none=True, exclude={"expected_version", "reason"}), body.reason)


@app.delete("/api/links/{lid}")
def delete_link(lid: str, reason: str = "", handle: str = Depends(with_actor)):
    return run(handle, core.retire_link, lid, reason)


# ---------------------------------------------------------------- baselines, export, evidence

@app.get("/api/features/{fid}/readiness")
def readiness(fid: str, handle: str = Depends(with_actor)):
    return run(handle, spec_export.readiness, fid)


@app.post("/api/features/{fid}/approve")
def approve(fid: str, body: ApproveIn, handle: str = Depends(with_actor)):
    return run(handle, spec_export.approve, fid, body.reason, body.expected_fingerprint, body.label)


@app.get("/api/baselines/{bid}")
def baseline(bid: str, handle: str = Depends(with_actor)):
    return run(handle, spec_export.get_baseline, bid)


@app.get("/api/baselines/{bid}/export")
def export(bid: str, format: Literal["json", "md", "bundle"] = "bundle", handle: str = Depends(with_actor)):
    ex = run(handle, spec_export.regenerate, bid)
    name = f"{ex['spec']['feature']['id']}-baseline-v{ex['baseline']['version_no']}"
    if format == "json":
        return PlainTextResponse(ex["json"], media_type="application/json",
                                 headers={"Content-Disposition": f'attachment; filename="{name}.json"', "X-Content-SHA256": ex["sha256"]})
    if format == "md":
        return PlainTextResponse(ex["markdown"], media_type="text/markdown",
                                 headers={"Content-Disposition": f'attachment; filename="{name}.md"'})
    return {"filename": name, "json": ex["json"], "markdown": ex["markdown"], "sha256": ex["sha256"],
            "recorded_sha256": ex["baseline"]["content_sha256"], "reproduced": ex["reproduced"], "schema_errors": ex["schema_errors"],
            "schema_id": spec_export.SPEC_SCHEMA_ID}


@app.get("/api/baselines/{bid}/diff")
def baseline_diff(bid: str, against: str = "current", handle: str = Depends(with_actor)):
    return run(handle, spec_export.diff, bid, against)


@app.get("/api/baselines/{bid}/github-preview")
def gh_preview(bid: str, handle: str = Depends(with_actor)):
    return run(handle, github_preview.preview, bid)


@app.post("/api/evidence/import")
def import_evidence(payload: dict, handle: str = Depends(with_actor)):
    return run(handle, evidence.import_evidence, payload)


@app.get("/api/schemas/{name}")
def json_schema(name: str):
    path = Path(__file__).resolve().parents[2] / "schemas" / f"{name}.schema.json"
    if not path.is_file() or "/" in name:
        raise ApiError(404, "not_found", "Unknown schema.")
    return PlainTextResponse(path.read_text(), media_type="application/schema+json")


# ---------------------------------------------------------------- catalogue

@app.get("/api/workspaces/{ws}/catalog")
def catalog_sources(ws: str, handle: str = Depends(with_actor)):
    return {"sources": run(handle, catalog.list_sources, ws)}


@app.post("/api/workspaces/{ws}/catalog/sources")
def catalog_create(ws: str, body: SourceIn, handle: str = Depends(with_actor)):
    return run(handle, catalog.create_source, ws, body.model_dump())


@app.post("/api/catalog/sources/{sid}/inspect")
def catalog_inspect(sid: str, body: LabelIn, handle: str = Depends(with_actor)):
    return run(handle, catalog.inspect_source, sid, body.label)


@app.post("/api/catalog/sources/{sid}/import")
def catalog_import(sid: str, payload: dict, label: str = Query(...), handle: str = Depends(with_actor)):
    return run(handle, catalog.import_snapshot, sid, label, payload)


@app.post("/api/catalog/sources/{sid}/intended")
def catalog_intended(sid: str, body: LabelIn, handle: str = Depends(with_actor)):
    return run(handle, catalog.intended_snapshot, sid, body.project_id, body.label)


@app.get("/api/catalog/snapshots/{snap}")
def catalog_snapshot(snap: str, handle: str = Depends(with_actor)):
    return run(handle, catalog.snapshot_view, snap)


@app.get("/api/catalog/compare")
def catalog_compare(a: str, b: str, handle: str = Depends(with_actor)):
    return run(handle, catalog.compare, a, b)


@app.get("/api/catalog/proposal")
def catalog_proposal(a: str, b: str, handle: str = Depends(with_actor)):
    return run(handle, catalog.change_proposal, a, b)


# ---------------------------------------------------------------- integrations (local adapters only)

@app.post("/api/projects/{pid}/composer/selection")
def composer_selection(pid: str, payload: dict, handle: str = Depends(with_actor)):
    return run(handle, composer_adapter.receive_selection, pid, payload)


@app.delete("/api/workspaces/{ws}/example")
def remove_example(ws: str, handle: str = Depends(with_actor)):
    from .seed import remove_example_workspace
    return run(handle, remove_example_workspace, ws)


app.include_router(lab_router)
app.include_router(law_router)


# ---------------------------------------------------------------- static UI

STATIC = os.environ.get("EXPLORER_STATIC_DIR") or str(Path(__file__).resolve().parents[2] / "frontend" / "dist")
if Path(STATIC, "index.html").is_file():
    app.mount("/assets", StaticFiles(directory=Path(STATIC, "assets")), name="assets")

    @app.get("/{path:path}", include_in_schema=False)
    def spa(path: str):
        if path.startswith("api/"):
            raise ApiError(404, "not_found", "Unknown API route.")
        f = Path(STATIC, path)
        if path and f.is_file() and Path(STATIC) in f.resolve().parents:
            return FileResponse(f)
        return FileResponse(Path(STATIC, "index.html"))
