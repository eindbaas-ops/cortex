"""HTTP routes for the context-engineering lab, the model library and the agent API."""
from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends, Header, Query
from fastapi.responses import PlainTextResponse
from pydantic import BaseModel, Field

from . import core, library
from .config import settings
from .core import ApiError
from .db import tx
from .lab import (delta_seed, evaluation, exercises, governance, ingest, mcp, ontology, portfolio, quality, retrieval,
                  sources, templates, vocab)

router = APIRouter()


def actor_handle(x_explorer_actor: str | None = Header(default=None)) -> str:
    from .identity import resolve
    return resolve(x_explorer_actor)


def run(handle: str, fn, *args, **kwargs):
    with tx() as conn:
        actor = core.get_actor(conn, handle)
        return fn(conn, actor, *args, **kwargs)


A = Depends(actor_handle)


# ---------------------------------------------------------------- models

class LabelIn(BaseModel):
    label: str
    lang: str
    kind: str = "synonym"
    expected_version: int
    reason: str = ""


class MergeIn(BaseModel):
    survivor_id: str
    absorbed_id: str
    reason: str = ""


class SourceIn(BaseModel):
    title: str
    attributes: dict[str, Any] = Field(default_factory=dict)
    passages: list[dict] = Field(default_factory=list)
    restricted: bool = False
    reason: str = ""


class SourcePatch(BaseModel):
    expected_version: int
    title: str | None = None
    attributes: dict[str, Any] = Field(default_factory=dict)
    passages: list[dict] | None = None
    reason: str


class GrantIn(BaseModel):
    handle: str
    purpose: str = ""
    reason: str = ""


class AskIn(BaseModel):
    query: str
    as_user: str | None = None
    as_of: str | None = None
    diagnostics: bool = False
    save: bool = True
    semantic: bool = False
    label: str = ""


class CompareIn(BaseModel):
    before_run_id: str
    after_run_id: str
    note: str = ""


class SubmitIn(BaseModel):
    rationale: str
    assistance: str = ""
    next_improvement: str = ""


class ReviewIn(BaseModel):
    scores: dict[str, Any] = Field(default_factory=dict)
    comment: str = ""


class EventIn(BaseModel):
    kind: str
    payload: dict[str, Any] = Field(default_factory=dict)
    attempt_id: str | None = None


class ArtefactIn(BaseModel):
    template: str
    title: str
    exercise_key: str = ""


class FaultsIn(BaseModel):
    faults: dict[str, Any] = Field(default_factory=dict)
    credential_state: str | None = None


class RunIn(BaseModel):
    mode: str = "sync"


class FolderIn(BaseModel):
    path: str
    label: str = ""
    include: list[str] | None = None
    sensitivity: str = "internal"
    trust: str = "approved"


class CodebaseIn(BaseModel):
    path: str
    docs: bool = True


class TestRunIn(BaseModel):
    output: str
    commit: str
    runner: str = "CortexSelfTest"
    ran_at: str | None = None


class SkipIn(BaseModel):
    reason: str


class EvalIn(BaseModel):
    label: str = ""
    semantic: bool = False


class JudgeIn(BaseModel):
    key: str
    verdict: str
    note: str = ""


class ModelIn(BaseModel):
    kind: str
    title: str
    origin: str = "authored"
    format: str | None = None
    source_text: str | None = None
    source_file: str = ""
    generator: dict[str, Any] | None = None
    owner: str = ""
    provenance: str = ""
    describes: list[str] = Field(default_factory=list)
    reason: str = ""


class ModelSourceIn(BaseModel):
    expected_version: int
    text: str
    reason: str = ""


class ModelStructureIn(BaseModel):
    expected_version: int
    structure: dict[str, Any]
    reason: str = ""


class LayoutIn(BaseModel):
    perspective: str = "diagram"
    positions: dict[str, Any]


class ApproveIn(BaseModel):
    expected_revision: int
    reason: str


class ScaleIn(BaseModel):
    sources: int = 1000
    passages_per: int = 3
    queries: int = 20


# ---------------------------------------------------------------- lab: case

@router.get("/api/lab/case")
def lab_case(handle: str = A):
    def f(conn, actor):
        ws = conn.execute(__import__("sqlalchemy").text("select id from workspace where slug=:s"), dict(s=delta_seed.SLUG)).first()
        if not ws or not core.role_in(conn, actor, ws[0]):
            return {"available": False}
        p = conn.execute(__import__("sqlalchemy").text("select id from project where workspace_id=:w and key=:k"),
                         dict(w=ws[0], k=delta_seed.PROJECT_KEY)).first()
        nxt = exercises.list_exercises(conn, actor, p[0])["next"] if p else None
        return {"available": bool(p), "project_id": str(p[0]) if p else None, "next": nxt, "fiction": delta_seed.FICTION}
    return run(handle, f)


@router.post("/api/lab/case/reset")
def lab_reset(handle: str = A):
    return run(handle, delta_seed.reset)


# ---------------------------------------------------------------- vocabulary

@router.get("/api/projects/{pid}/vocabulary")
def get_vocab(pid: str, handle: str = A):
    return run(handle, vocab.vocabulary, pid)


@router.post("/api/concepts/{cid}/labels")
def add_label(cid: str, body: LabelIn, handle: str = A):
    return run(handle, vocab.add_label, cid, body.label, body.lang, body.kind, body.expected_version, body.reason)


@router.delete("/api/concepts/{cid}/labels")
def remove_label(cid: str, label: str, lang: str, expected_version: int, handle: str = A):
    return run(handle, vocab.remove_label, cid, label, lang, expected_version)


@router.get("/api/concepts/merge-preview")
def merge_preview(survivor: str, absorbed: str, handle: str = A):
    return run(handle, vocab.merge_preview, survivor, absorbed)


@router.post("/api/concepts/merge")
def merge(body: MergeIn, handle: str = A):
    return run(handle, vocab.merge, body.survivor_id, body.absorbed_id, body.reason)


@router.get("/api/projects/{pid}/concepts/resolve/{sid}")
def resolve(pid: str, sid: str, handle: str = A):
    return run(handle, vocab.resolve, pid, sid)


# ---------------------------------------------------------------- sources

@router.get("/api/projects/{pid}/sources")
def list_sources(pid: str, handle: str = A):
    return run(handle, sources.list_sources, pid)


@router.post("/api/projects/{pid}/sources")
def create_source(pid: str, body: SourceIn, handle: str = A):
    return run(handle, sources.create_source, pid, body.title, body.attributes, body.passages, None, body.restricted, body.reason)


@router.get("/api/sources/{sid}")
def source_detail(sid: str, handle: str = A):
    return run(handle, sources.source_detail, sid)


@router.patch("/api/sources/{sid}")
def revise_source(sid: str, body: SourcePatch, handle: str = A):
    ch: dict = {"attributes": body.attributes}
    if body.title is not None:
        ch["title"] = body.title
    return run(handle, sources.revise_source, sid, body.expected_version, ch, body.passages, body.reason)


@router.post("/api/objects/{oid}/grants")
def grant(oid: str, body: GrantIn, handle: str = A):
    return run(handle, sources.grant, oid, body.handle, body.purpose)


@router.post("/api/objects/{oid}/revoke")
def revoke(oid: str, body: GrantIn, handle: str = A):
    return run(handle, sources.revoke, oid, body.handle, body.reason)


@router.get("/api/claims/{cid}/trace")
def trace(cid: str, handle: str = A):
    def f(conn, actor):
        t = sources.trace_claim(conn, actor, cid)
        c = t["claim"]
        p = core.load_project(conn, actor, c["project_id"])
        if exercises.is_lab_project(conn, p):
            exercises.record_event(conn, actor, p["id"], "trace", {"claim": c["stable_id"]})
        return t
    return run(handle, f)


# ---------------------------------------------------------------- retrieval

@router.post("/api/projects/{pid}/ask")
def ask(pid: str, body: AskIn, handle: str = A):
    if body.save:
        return run(handle, retrieval.run_and_save, pid, body.query, body.as_user, body.as_of, body.label, body.diagnostics, body.semantic)
    return run(handle, retrieval.retrieve, pid, body.query, body.as_user, body.as_of, body.diagnostics, True, body.semantic)


@router.get("/api/projects/{pid}/runs")
def runs(pid: str, handle: str = A):
    return {"runs": run(handle, retrieval.list_runs, pid)}


@router.get("/api/runs/compare")
def compare_runs(a: str, b: str, handle: str = A):
    return run(handle, retrieval.compare_runs, a, b)


@router.get("/api/runs/{rid}")
def get_run(rid: str, handle: str = A):
    return run(handle, retrieval.get_run, rid)


@router.post("/api/projects/{pid}/comparisons")
def save_comparison(pid: str, body: CompareIn, handle: str = A):
    return run(handle, retrieval.save_comparison, pid, body.before_run_id, body.after_run_id, body.note)


@router.get("/api/projects/{pid}/comparisons")
def comparisons(pid: str, handle: str = A):
    return {"comparisons": run(handle, retrieval.list_comparisons, pid)}


@router.post("/api/runs/{rid}/save-answer")
def save_answer(rid: str, handle: str = A):
    return run(handle, retrieval.save_answer, rid)


@router.get("/api/projects/{pid}/answers")
def answers(pid: str, handle: str = A):
    return {"answers": run(handle, retrieval.answers, pid)}


@router.post("/api/answers/{aid}/revalidate")
def revalidate(aid: str, handle: str = A):
    return run(handle, retrieval.revalidate, aid)


# ---------------------------------------------------------------- practice

@router.get("/api/projects/{pid}/exercises")
def list_ex(pid: str, handle: str = A):
    return run(handle, exercises.list_exercises, pid)


@router.post("/api/projects/{pid}/exercises/{key}/start")
def start_ex(pid: str, key: str, handle: str = A):
    return run(handle, exercises.start, pid, key)


@router.get("/api/attempts/{aid}")
def get_attempt(aid: str, handle: str = A):
    return run(handle, exercises.get_attempt, aid)


@router.post("/api/attempts/{aid}/hint/{n}")
def hint(aid: str, n: int, handle: str = A):
    return run(handle, exercises.hint, aid, n)


@router.post("/api/attempts/{aid}/check")
def check(aid: str, handle: str = A):
    return run(handle, exercises.run_checks, aid)


@router.post("/api/attempts/{aid}/submit")
def submit(aid: str, body: SubmitIn, handle: str = A):
    return run(handle, exercises.submit, aid, body.rationale, body.assistance, body.next_improvement)


@router.post("/api/attempts/{aid}/review")
def review(aid: str, body: ReviewIn, handle: str = A):
    return run(handle, exercises.review, aid, body.scores, body.comment)


@router.post("/api/attempts/{aid}/critique")
def critique(aid: str, handle: str = A):
    return run(handle, exercises.critique, aid)


@router.post("/api/projects/{pid}/lab-events")
def lab_event(pid: str, body: EventIn, handle: str = A):
    return run(handle, exercises.record_event, pid, body.kind, body.payload, body.attempt_id)


@router.get("/api/projects/{pid}/lab-events")
def lab_events(pid: str, kind: str, handle: str = A):
    def f(conn, actor):
        p = core.load_project(conn, actor, pid)
        return {"events": exercises.lab_events(conn, p["id"], kind)}
    return run(handle, f)


@router.get("/api/templates")
def get_templates():
    return {"text": templates.TEXT, "tables": templates.TABLES, "labels": templates.LABELS,
            "limits": [{"template": t, "section": s, "words": n} for (t, s), n in templates.WORD_LIMITS.items()],
            "fit_gap_dimensions": templates.FIT_GAP_DIMENSIONS}


@router.post("/api/projects/{pid}/artefacts")
def create_artefact(pid: str, body: ArtefactIn, handle: str = A):
    if body.template not in templates.LABELS:
        raise ApiError(422, "unknown_template", "Unknown template.")

    def f(conn, actor):
        attrs = {"template": body.template, "lifecycle": "draft", "learning_record": True, **templates.skeleton(body.template)}
        if body.exercise_key:
            attrs["exercise_key"] = body.exercise_key
        return core.create_object(conn, actor, pid, "artefact", body.title or templates.LABELS[body.template], attrs,
                                  reason="Created from template")
    return run(handle, f)


@router.get("/api/artefacts/{oid}/validate")
def validate_artefact(oid: str, handle: str = A):
    def f(conn, actor):
        o = core.load_object(conn, actor, oid)
        return {"checks": templates.validate(o["attributes"].get("template", "other"), o["attributes"],
                                             exercises.known_sources(conn, o["project_id"]))}
    return run(handle, f)


# ---------------------------------------------------------------- ontology, quality, governance

@router.get("/api/projects/{pid}/ontology/validate")
def onto_validate(pid: str, handle: str = A):
    return run(handle, ontology.validate_model, pid)


@router.get("/api/projects/{pid}/ontology/work-order/{sid}")
def onto_answer(pid: str, sid: str, handle: str = A):
    return run(handle, ontology.answer_work_order, pid, sid)


@router.get("/api/projects/{pid}/quality")
def quality_queue(pid: str, handle: str = A):
    return run(handle, quality.queue, pid)


@router.get("/api/projects/{pid}/access-review")
def access_review(pid: str, handle: str = A):
    return run(handle, governance.access_review, pid)


@router.post("/api/projects/{pid}/permission-probe")
def permission_probe(pid: str, handle: str = A):
    return run(handle, governance.probe, pid)


@router.get("/api/projects/{pid}/permission-probe")
def last_probe(pid: str, handle: str = A):
    def f(conn, actor):
        p = core.load_project(conn, actor, pid)
        return {"probe": governance.latest_probe(conn, p["id"])}
    return run(handle, f)


# ---------------------------------------------------------------- ingestion

@router.get("/api/projects/{pid}/connectors")
def connectors(pid: str, handle: str = A):
    return {"connectors": run(handle, ingest.connectors, pid)}


@router.post("/api/connectors/{cid}/run")
def connector_run(cid: str, body: RunIn, handle: str = A):
    return run(handle, ingest.run, cid, body.mode)


@router.post("/api/projects/{pid}/connectors/folder")
def connector_folder(pid: str, body: FolderIn, handle: str = A):
    return run(handle, ingest.create_folder_connector, pid, body.label, body.path, body.include, body.sensitivity, body.trust)


@router.post("/api/projects/{pid}/codebase/sync")
def codebase_sync(pid: str, body: CodebaseIn, handle: str = A):
    from . import codebase
    return run(handle, codebase.sync, pid, body.path, body.docs)


@router.post("/api/projects/{pid}/test-runs")
def test_run(pid: str, body: TestRunIn, handle: str = A):
    from . import codebase
    return run(handle, codebase.import_test_run, pid, body.model_dump())


class AssistAskIn(BaseModel):
    query: str


class DraftIn(BaseModel):
    focus: str = ""


class ArticleIn(BaseModel):
    title: str = ""
    url: str
    concept_id: str | None = None
    new_concept: str | None = None


@router.post("/api/projects/{pid}/link-article")
def link_article(pid: str, body: ArticleIn, handle: str = A):
    """A news article (title and address only) classified under a concept, confirmed by the person in the sidebar."""
    from . import articles
    return run(handle, articles.link, pid, body.title, body.url, body.concept_id, body.new_concept)


class LogicIn(BaseModel):
    premises: list[str] = []
    conclusion: str = ""
    formulas: list[str] = []


@router.post("/api/logic/check")
def logic_check(body: LogicIn):
    """Pure computation: validity of an argument, or consistency of a set of formulas. Stores nothing."""
    from . import logic
    if body.formulas:
        return logic.check_consistency(body.formulas)
    return logic.check_argument(body.premises, body.conclusion)


@router.post("/api/objects/{oid}/recheck")
def logic_recheck(oid: str, handle: str = A):
    from . import arguments
    return run(handle, arguments.recheck, oid)


@router.get("/api/assist/status")
def assist_status():
    from . import llm
    return llm.status()


@router.post("/api/projects/{pid}/assist/ask")
def assist_ask(pid: str, body: AssistAskIn, handle: str = A):
    """Claude answers from the passages the asker may read. Runs only on this request."""
    from . import assist
    return run(handle, assist.ask, pid, body.query)


@router.post("/api/projects/{pid}/objects/{oid}/assist/draft-requirements")
def assist_draft(pid: str, oid: str, body: DraftIn, handle: str = A):
    """Claude reads a component's code and proposes requirements, criteria and test links for the owner to accept."""
    from . import assist
    return run(handle, assist.draft_requirements, pid, oid, body.focus)


@router.get("/api/writing")
def writing_pieces(handle: str = A):
    """CORTEX's pieces, read-only. Only for a person who owns a real (non-example) workspace: it is their own writing."""
    from . import writing

    def f(conn, actor):
        from .db import scalar
        owns = scalar(conn, """select 1 from membership m join workspace w on w.id=m.workspace_id join app_user u on u.id=m.user_id
                               where m.user_id=:u and m.role='owner' and not w.is_example and u.kind='person' and not u.simulated limit 1""",
                      u=actor["id"])
        if not owns:
            raise ApiError(403, "owner_only", "Writing shows the owner's own CORTEX pieces.")
        if not writing.enabled():
            return {"connected": False, "enabled": False, "pieces": [], "note": "Writing is switched off. Your writing stays in CORTEX."}
        return writing.pieces(conn, actor)
    return run(handle, f)


@router.post("/api/connectors/{cid}/faults")
def connector_faults(cid: str, body: FaultsIn, handle: str = A):
    return run(handle, ingest.set_faults, cid, body.faults, body.credential_state)


@router.post("/api/connectors/{cid}/retry")
def connector_retry(cid: str, handle: str = A):
    return run(handle, ingest.retry_failed, cid)


@router.post("/api/ingest-items/{iid}/skip")
def skip_item(iid: str, body: SkipIn, handle: str = A):
    def f(conn, actor):
        from .db import row, execute
        it = row(conn, "select i.*, c.project_id from ingest_item i join ingest_connector c on c.id=i.connector_id where i.id=cast(:i as uuid)", i=iid)
        if not it:
            raise ApiError(404, "not_found", "Item not found.")
        core.load_project(conn, actor, it["project_id"], write=True)
        if not body.reason.strip():
            raise ApiError(422, "reason_required", "Say why the item is skipped.")
        execute(conn, "update ingest_item set status='skipped', error=:r, updated_at=now() where id=:i", r="Skipped: " + body.reason, i=it["id"])
        return {"skipped": it["external_id"]}
    return run(handle, f)


@router.post("/api/projects/{pid}/ingest/webhook")
def ingest_webhook(pid: str, payload: dict, handle: str = A):
    return run(handle, ingest.webhook, pid, payload)


# ---------------------------------------------------------------- evaluation, MCP, portfolio

@router.get("/api/projects/{pid}/eval/questions")
def eval_questions(pid: str, handle: str = A):
    return {"questions": run(handle, evaluation.questions, pid)}


@router.post("/api/projects/{pid}/eval/runs")
def eval_run(pid: str, body: EvalIn, handle: str = A):
    return run(handle, evaluation.run, pid, body.label, body.semantic)


@router.get("/api/projects/{pid}/eval/runs")
def eval_runs(pid: str, handle: str = A):
    return {"runs": run(handle, evaluation.list_runs, pid)}


@router.get("/api/eval/runs/{rid}")
def eval_get(rid: str, handle: str = A):
    return run(handle, evaluation.get_run, rid)


@router.get("/api/eval/compare")
def eval_compare(a: str, b: str, handle: str = A):
    return run(handle, evaluation.compare, a, b)


@router.post("/api/eval/runs/{rid}/judge")
def eval_judge(rid: str, body: JudgeIn, handle: str = A):
    return run(handle, evaluation.judge, rid, body.key, body.verdict, body.note)


@router.post("/api/projects/{pid}/mcp/parity")
def mcp_parity(pid: str, handle: str = A):
    return run(handle, mcp.parity, pid)


@router.get("/api/projects/{pid}/mcp/parity")
def mcp_parity_latest(pid: str, handle: str = A):
    def f(conn, actor):
        return {"parity": mcp.latest_parity(conn, core.load_project(conn, actor, pid)["id"])}
    return run(handle, f)


@router.get("/api/mcp/tools")
def mcp_tools():
    return {"tools": mcp.TOOLS, "protocol": mcp.PROTOCOL, "command": "scripts/explorer mcp svc-support-agent"}


@router.get("/api/projects/{pid}/skills")
def skills(pid: str, handle: str = A):
    return run(handle, portfolio.skills, pid)


@router.post("/api/projects/{pid}/onboarding")
def onboarding_record(pid: str, body: dict, handle: str = A):
    return run(handle, portfolio.record_session, pid, body)


@router.get("/api/projects/{pid}/onboarding")
def onboarding_list(pid: str, handle: str = A):
    return {"sessions": run(handle, portfolio.sessions, pid)}


@router.post("/api/lab/scale-test")
def scale(body: ScaleIn, handle: str = A):
    return run(handle, portfolio.scale_test, body.sources, body.passages_per, body.queries)


@router.get("/api/projects/{pid}/case-study")
def case_study(pid: str, redact: bool = False, fmt: str = Query("json", alias="format"), handle: str = A):
    r = run(handle, portfolio.case_study, pid, redact)
    if fmt == "md":
        return PlainTextResponse(r["markdown"], media_type="text/markdown",
                                 headers={"Content-Disposition": 'attachment; filename="case-study.md"'})
    return r


# ---------------------------------------------------------------- model library

@router.get("/api/library")
def lib_catalogue(kind: str | None = None, q: str | None = None, approved_only: bool = False, handle: str = A):
    return {"models": run(handle, library.catalogue, kind, q, approved_only), "kinds": [{"key": k, **v} for k, v in library.KINDS.items()],
            "categories": library.CATEGORIES, "formats": library.FORMAT_LABELS}


@router.get("/api/library/coverage")
def lib_coverage(handle: str = A):
    return {"projects": run(handle, library.coverage), "categories": library.CATEGORIES}


@router.get("/api/projects/{pid}/models")
def lib_project(pid: str, handle: str = A):
    return run(handle, library.list_project, pid)


@router.post("/api/projects/{pid}/models")
def lib_create(pid: str, body: ModelIn, handle: str = A):
    return run(handle, library.create, pid, body.kind, body.title, body.origin, body.format, body.source_text, body.source_file,
               body.generator, body.owner, body.provenance, body.describes, body.reason)


@router.post("/api/projects/{pid}/models/generate-missing")
def lib_generate_missing(pid: str, handle: str = A):
    return run(handle, library.generate_missing, pid)


@router.post("/api/models/{mid}/editable-copy")
def lib_copy(mid: str, handle: str = A):
    return run(handle, library.editable_copy, mid)


@router.get("/api/models/{mid}/diff")
def lib_diff(mid: str, a: int, b: int, handle: str = A):
    return run(handle, library.compare, mid, a, b)


@router.get("/api/models/{mid}")
def lib_detail(mid: str, handle: str = A):
    return run(handle, library.detail, mid)


@router.put("/api/models/{mid}/source")
def lib_source(mid: str, body: ModelSourceIn, handle: str = A):
    return run(handle, library.update_source, mid, body.expected_version, body.text, body.reason)


@router.put("/api/models/{mid}/structure")
def lib_structure(mid: str, body: ModelStructureIn, handle: str = A):
    return run(handle, library.update_structure, mid, body.expected_version, body.structure, body.reason)


@router.post("/api/models/{mid}/refresh")
def lib_refresh(mid: str, handle: str = A):
    return run(handle, library.refresh, mid)


@router.put("/api/models/{mid}/layout")
def lib_layout(mid: str, body: LayoutIn, handle: str = A):
    return run(handle, library.save_layout, mid, body.perspective, body.positions)


@router.post("/api/models/{mid}/approve")
def lib_approve(mid: str, body: ApproveIn, handle: str = A):
    return run(handle, library.approve, mid, body.expected_revision, body.reason)


@router.get("/api/models/{mid}/export")
def lib_export(mid: str, perspective: str = "json", handle: str = A):
    def f(conn, actor):
        d = library.detail(conn, actor, mid)
        if perspective == "agent":
            return library.agent_export(conn, actor, mid)
        if perspective == "original":
            if not d["original_source"]:
                raise ApiError(404, "no_original", "Generated models have no original file.")
            return {"text": d["original_source"], "file": d["attributes"].get("source_file") or f"{d['stable_id']}.txt"}
        pv = library.render(perspective, d["attributes"].get("structure") or {}, d["attributes"])
        return pv
    r = run(handle, f)
    if isinstance(r, dict) and "text" in r:
        ext = {"sql": "sql", "mermaid": "mmd", "turtle": "ttl", "json": "json", "n8n_json": "json", "openapi_json": "json",
               "openapi_yaml": "yaml", "json_schema": "json"}.get(r.get("format"), "txt")
        name = r.get("file") or f"model.{ext}"
        return PlainTextResponse(r["text"], headers={"Content-Disposition": f'attachment; filename="{name}"'})
    return r


@router.post("/api/projects/{pid}/models/import")
def lib_import(pid: str, body: dict, handle: str = A):
    from .model_formats import FormatError
    from .model_imports import detect
    text, name = str(body.get("text") or ""), str(body.get("filename") or "")
    if len(text) > 500000:
        raise ApiError(413, "too_large", "Model files up to 500 KB.")
    try:
        fmt = body.get("format") or detect(name, text)
    except FormatError as e:
        raise ApiError(422, "unrecognised", str(e))
    if fmt not in library.KIND_FOR_FORMAT:
        raise ApiError(422, "unknown_format", f"Unknown format {fmt}.")
    kind = body.get("kind") or library.KIND_FOR_FORMAT[fmt]
    return run(handle, library.create, pid, kind, body.get("title") or name or "Imported model", "imported", fmt, text, name,
               None, body.get("owner", ""), "", body.get("describes") or [], "Imported")


@router.get("/api/projects/{pid}/trace-chain/{sid}")
def trace_chain(pid: str, sid: str, handle: str = A):
    return run(handle, library.trace_chain, pid, sid)


# ---------------------------------------------------------------- agent API (read-only, approved content)

@router.get("/api/agent/models")
def agent_models(kind: str | None = None, handle: str = A):
    return {"schema": "explorer.model-list/v1", "models": [
        {"project": m["project_key"], "id": m["stable_id"], "kind": m["kind"], "title": m["title"],
         "approved_revision": m["approved_revision"], "url": f"/api/agent/models/{m['project_key']}/{m['stable_id']}"}
        for m in run(handle, library.catalogue, kind, None, True)]}


@router.get("/api/agent/models/{project_key}/{sid}")
def agent_model(project_key: str, sid: str, revision: int | None = None, handle: str = A):
    def f(conn, actor):
        p = mcp._project(conn, actor, project_key)
        o = core.find_by_stable_id(conn, actor, p["id"], sid)
        if not o or o["type_key"] != "library_model":
            raise ApiError(404, "not_found", "No such model, or not permitted.")
        return library.agent_export(conn, actor, o["id"], revision)
    return run(handle, f)


@router.get("/api/agent/specs/{project_key}")
def agent_specs(project_key: str, handle: str = A):
    def f(conn, actor):
        p = mcp._project(conn, actor, project_key)
        return {"schema": "explorer.spec-list/v1", "project": p["key"],
                "specs": [s | {"export": f"/api/baselines/{s['id']}/export?format=json"} for s in library.agent_specs(conn, actor, p["id"])]}
    return run(handle, f)


# ---------------------------------------------------------------- home digest

@router.get("/api/home/digest")
def home_digest(handle: str = A):
    """What needs attention, across the projects this actor can read. Only real records; empty lists stay empty."""
    def f(conn, actor):
        from .db import rows as R
        ws_ids = [w["id"] for w in core.list_workspaces(conn, actor)]
        if not ws_ids:
            return {"practice": None, "decisions": [], "reviews": [], "affected": []}
        ids = [str(x) for x in ws_ids]
        vis = core.visible_sql("o")
        decisions = R(conn, f"""select o.id, o.stable_id, o.title, o.type_key, o.project_id, p.key as project_key, o.updated_at,
                               o.attributes->>'decision' as decision
                               from design_object o join project p on p.id=o.project_id
                               where o.workspace_id = any(cast(:w as uuid[])) and o.type_key='decision' and o.retired_at is null
                               and {vis} order by o.updated_at desc limit 5""", w=ids, u=actor["id"])
        reviews = []
        for r in R(conn, f"""select l.id, l.project_id, p.key as project_key, s.stable_id as a, t.stable_id as b, l.type_key
                            from design_link l join project p on p.id=l.project_id
                            join design_object s on s.id=l.source_id join design_object t on t.id=l.target_id
                            join design_object o on o.id=l.source_id
                            where l.workspace_id = any(cast(:w as uuid[])) and l.confidence='inferred' and l.retired_at is null
                            and {vis} and {core.visible_sql('t')} order by l.created_at desc limit 5""", w=ids, u=actor["id"]):
            reviews.append({"kind": "inferred_link", "project_id": str(r["project_id"]), "project_key": r["project_key"],
                            "label": f"Confirm or reject inferred link {r['a']} {r['type_key'].replace('_', ' ')} {r['b']}", "view": "review"})
        for r in R(conn, """select a.id, a.project_id, p.key as project_key, a.exercise_key, u.handle from exercise_attempt a
                            join project p on p.id=a.project_id join app_user u on u.id=a.user_id
                            where p.workspace_id = any(cast(:w as uuid[])) and a.status='submitted' order by a.submitted_at desc limit 5""", w=ids):
            reviews.append({"kind": "attempt", "project_id": str(r["project_id"]), "project_key": r["project_key"],
                            "label": f"Review the submitted exercise {r['exercise_key']} by {r['handle']}", "view": "practice"})
        for m in library.catalogue(conn, actor):
            if m.get("status") == "changed since approval":
                reviews.append({"kind": "model", "project_id": m["project_id"], "project_key": m["project_key"],
                                "label": f"{m['stable_id']} {m['title']} changed after approval", "view": "models", "sel": m["id"]})
        affected = []
        for p in R(conn, "select id, key from project where workspace_id = any(cast(:w as uuid[]))", w=ids):
            try:
                for a in retrieval.answers(conn, actor, p["id"]):
                    if a.get("status") == "needs_revalidation":
                        affected.append({"project_id": str(p["id"]), "project_key": p["key"], "view": "retrieval",
                                         "label": f"Saved answer “{a['query'][:60]}” needs revalidation: {'; '.join(a.get('reasons', []))[:120]}"})
            except ApiError:
                pass
        practice = next_practice(conn, actor)
        return {"practice": practice, "decisions": decisions, "reviews": reviews[:8], "affected": affected[:8]}
    return run(handle, f)


def next_practice(conn, actor):
    """The learner's next exercise: the Delta case first, then the transfer scenario once the case is done."""
    from .db import row as R1
    out = None
    for key in ("DPS", "FOB"):
        p = R1(conn, """select p.id from project p join workspace w on w.id=p.workspace_id
                        join membership m on m.workspace_id=w.id and m.user_id=:u
                        where w.slug='example-delta' and p.key=:k""", u=actor["id"], k=key)
        if not p:
            continue
        try:
            ex = exercises.list_exercises(conn, actor, p["id"])
        except ApiError:
            continue
        nxt = ex.get("next")
        started = [e for e in ex["exercises"] if e["status"] == "in_progress"]
        done = sum(1 for e in ex["exercises"] if e["status"] in ("submitted", "reviewed"))
        cur = started[0] if started else nxt
        out = {"project_id": str(p["id"]), "scenario": ex.get("scenario"),
               "exercise": cur and {k: cur[k] for k in ("key", "module", "title", "goal", "status", "view")},
               "done": done, "total": len(ex["exercises"])}
        if cur:
            return out
    return out
