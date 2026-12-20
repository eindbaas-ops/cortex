"""Seed: local users, the removable example workspace with the Composer "Develop into research" feature, an
isolated second workspace, a personal space, and the schema catalogue fixtures.

Idempotent: run on every start; existing records are left alone. `python -m ontology_explorer.seed --remove-example`
deletes the example workspace and everything in it.
"""
from __future__ import annotations

import copy
import os
import sqlite3
import sys
from pathlib import Path

import psycopg
from sqlalchemy.engine import Connection

from . import catalog, core
from .core import ApiError
from .db import execute, row, rows, scalar, tx
from .registry import sync_registry

DATA = Path(__file__).resolve().parents[2] / ".data"
EXAMPLE_SLUG = "example-cortex"
ISOLATED_SLUG = "example-isolated-client"

PASSAGE = ("[Illustrative passage] When a firm can ask a capable model for expert advice at almost no cost, the old "
           "reason to hire a consultancy weakens. Yet firms still buy. Perhaps what they buy was never only expertise: "
           "it was accountability, coordination and someone to absorb blame.")


def admin_dsn(db: str) -> str:
    port = os.environ.get("EXPLORER_PG_PORT", "54329")
    return f"postgresql://explorer_admin@127.0.0.1:{port}/{db}"


def ro_dsn(db: str) -> str:
    port = os.environ.get("EXPLORER_PG_PORT", "54329")
    return f"postgresql://explorer_catalog_ro@127.0.0.1:{port}/{db}"


def ensure_env() -> None:
    """Configure catalogue DSNs as environment variables (names only are stored in the database)."""
    os.environ.setdefault("EXPLORER_CATALOG_DSN", ro_dsn(os.environ.get("EXPLORER_DB_NAME", "explorer")))
    os.environ.setdefault("EXPLORER_SANDBOX_DSN", ro_dsn("composer_sandbox"))
    os.environ.setdefault("EXPLORER_SQLITE_FIXTURE", str(DATA / "fixtures" / "cortex-fixture.sqlite"))


SANDBOX_DDL = """
create schema if not exists composer;
comment on schema composer is 'Disposable sandbox standing in for a second application. Not Composer''s real database.';
create table if not exists composer.manuscripts (
  id uuid primary key, title text not null, current_revision integer not null default 1, updated_at timestamptz not null default now());
create table if not exists composer.manuscript_revisions (
  manuscript_id uuid not null references composer.manuscripts(id), revision integer not null, body text not null,
  created_at timestamptz not null default now(), primary key (manuscript_id, revision));
create table if not exists composer.research_proposals (
  id uuid primary key,
  request_id text not null unique,
  manuscript_id uuid not null references composer.manuscripts(id),
  source_revision integer not null,
  passage text not null,
  status text not null default 'pending' check (status in ('pending','accepted','rejected','invalid')),
  payload jsonb,
  created_at timestamptz not null default now());
comment on table composer.research_proposals is 'PROPOSED for Develop into research (illustrative).';
create index if not exists research_proposals_manuscript on composer.research_proposals(manuscript_id, source_revision);
"""


def ensure_sandbox_and_role() -> None:
    db = os.environ.get("EXPLORER_DB_NAME", "explorer")
    with psycopg.connect(admin_dsn("postgres"), autocommit=True) as c:
        if not c.execute("select 1 from pg_roles where rolname='explorer_catalog_ro'").fetchone():
            # Least privilege: can log in and read the system catalogue; owns nothing and is granted no table access.
            c.execute("create role explorer_catalog_ro login nosuperuser nocreatedb nocreaterole noinherit")
        if not c.execute("select 1 from pg_database where datname='composer_sandbox'").fetchone():
            c.execute("create database composer_sandbox")
        for d in (db, "composer_sandbox"):
            c.execute(f'grant connect on database "{d}" to explorer_catalog_ro')
    with psycopg.connect(admin_dsn("composer_sandbox"), autocommit=True) as c:
        c.execute(SANDBOX_DDL)
        c.execute("grant usage on schema composer to explorer_catalog_ro")
    with psycopg.connect(admin_dsn(db), autocommit=True) as c:
        c.execute("revoke all on all tables in schema public from explorer_catalog_ro")
        # The migration identifier is metadata, not application data: the catalogue may read it.
        if c.execute("select to_regclass('public.alembic_version')").fetchone()[0]:
            c.execute("grant select on public.alembic_version to explorer_catalog_ro")


def ensure_sqlite_fixture() -> str:
    path = Path(os.environ["EXPLORER_SQLITE_FIXTURE"])
    path.parent.mkdir(parents=True, exist_ok=True)
    if not path.exists():
        c = sqlite3.connect(path)
        c.executescript("""
            create table records (id text primary key, kind text not null, title text not null, body text,
                                  fields text, version integer not null default 1, verified integer not null default 0);
            create table links (id text primary key, from_id text not null references records(id), to_id text not null references records(id),
                                relation text not null, unique(from_id, to_id, relation));
            create index records_kind on records(kind);""")
        c.commit()
        c.close()
    return str(path)


def ensure_user(conn: Connection, handle: str, name: str) -> dict:
    execute(conn, "insert into app_user(handle, display_name) values (:h,:n) on conflict (handle) do nothing", h=handle, n=name)
    return core.get_actor(conn, handle)


def ensure_workspace(conn: Connection, slug: str, name: str, kind: str, example: bool, members: list[tuple[dict, str]]) -> dict:
    execute(conn, "insert into workspace(slug, name, kind, is_example) values (:s,:n,:k,:e) on conflict (slug) do nothing",
            s=slug, n=name, k=kind, e=example)
    ws = row(conn, "select * from workspace where slug=:s", s=slug)
    for user, role in members:
        execute(conn, "insert into membership(workspace_id, user_id, role) values (:w,:u,:r) on conflict do nothing",
                w=ws["id"], u=user["id"], r=role)
    return ws


class Builder:
    def __init__(self, conn, actor, project):
        self.conn, self.actor, self.p = conn, actor, project
        self.ids: dict[str, str] = {}

    def obj(self, sid, type_key, title, status="draft", design_state="intended", **attrs):
        o = core.create_object(self.conn, self.actor, self.p["id"], type_key, title, attrs, status=status, stable_id=sid,
                               design_state=design_state, reason="Seeded example", is_example=True)
        self.ids[sid] = o["id"]
        return o

    def link(self, s, t, d, confidence="confirmed", rationale=""):
        return core.create_link(self.conn, self.actor, t, self.ids[s], self.ids[d], confidence, rationale, reason="Seeded example")

    def pos(self, layout: dict):
        core.save_positions(self.conn, self.actor, self.p["id"], "map",
                            [{"object_id": self.ids[k], "x": x, "y": y, "pinned": True} for k, (x, y) in layout.items()])


def seed_composer(conn: Connection, ramon: dict, ws: dict) -> dict:
    p = core.create_project(conn, ramon, ws["id"], "CMP", "Composer / Develop into research",
                            "Specify Composer's \"Develop into research\" so its approved scope can go to a coding agent "
                            "without reconstructing the conversation.",
                            "Decide where the research skill runs first (DEC-001).")
    b = Builder(conn, ramon, p)
    b.obj("OBJ-001", "objective", "Turn writing into reviewable research without losing the author's words",
          description="The author's manuscript stays the source of truth; research is proposed beside it.",
          measure="Every accepted proposal traces to an unchanged source passage and revision.")
    b.obj("STK-001", "stakeholder", "Researcher (author)", role="Writes in Composer, reviews proposals",
          interest="Keep original words; get a usable research proposal quickly.")
    b.obj("STK-002", "stakeholder", "Receiving engineering agent", role="Implements the approved scope in the Composer repository",
          interest="A complete, unambiguous specification with tests to aim at.")
    b.obj("PRC-001", "process", "Today: copy a passage into a chat and rebuild context by hand",
          steps=["Copy the passage out of the manuscript", "Paste it into a chat with hand-picked context",
                 "Read the answer and copy useful parts back", "Lose track of which revision the answer was about"])
    b.obj("FEAT-001", "feature", "Develop into research",
          problem="Turning a passage into research means copying it out of Composer and rebuilding context by hand, "
                  "which loses the link to the source revision and mixes private material across workspaces.",
          actor="Researcher writing in Composer",
          outcome="From a selected passage, the researcher reviews a structured research proposal while the manuscript stays untouched.",
          current_process="Manual copy into a chat (PRC-001).",
          scope=["Selection action in Composer", "Authorised context retrieval for one workspace",
                 "n8n workflow calling a versioned research skill with a configurable model",
                 "Validation of the proposal before anyone sees it", "Author review: accept or reject"],
          exclusions=["Publishing anything (Convergency handoff stays separate)", "Writing citations the model cannot support",
                      "Editing the manuscript automatically", "iPad sketch import"],
          constraints=["Works with Ollama stopped and no paid credentials (degrades to a clear 'unavailable' state)",
                       "Private workspaces never leak into another workspace's context"],
          target_repository="eindbaas-ops/cortex", base_revision="41d92fa", base_revision_verified=False,
          requesting_department="Human owner (Ramon), research practice",
          inputs=["Selected passage text and range", "Manuscript ID and source revision", "Workspace ID"],
          outputs=["Validated research proposal (pending review)", "Stale-source warning when the manuscript moved on"],
          systems=["Composer (web/composer)", "CortexServer loopback API", "n8n", "Research skill", "Ollama or configured model"],
          security="Context retrieval restricted to the requesting workspace; no credentials in payloads; model calls only through the configured route.",
          open_questions=["Who reviews proposals when the author is away?"])
    b.obj("STORY-001", "story", "Develop a passage into research",
          as_a="a researcher", i_want="to select a passage in Composer and choose “Develop into research”",
          so_that="I can review a research proposal while preserving my original words",
          main_path=["Select a passage in a manuscript", "Choose “Develop into research”",
                     "Composer sends the passage, manuscript ID and revision with a new request ID",
                     "Context is retrieved from this workspace only", "The research skill drafts a proposal",
                     "The proposal is validated", "The author reviews and accepts or rejects it"],
          alternatives=["The manuscript changed while the proposal was prepared: show a stale-source warning",
                        "The author rejects the proposal: nothing is stored as accepted"],
          failures=["The model returns malformed output: show an error, create no accepted records",
                    "The connection drops: retrying with the same request ID yields one proposal",
                    "Ollama is stopped: report that the research route is unavailable"])
    reqs = [
        ("REQ-001", "Preserve the selected passage and source revision",
         "The proposal stores the selected passage and the manuscript revision it came from; the manuscript is never modified by the workflow.",
         ("a selection made at revision 7", "a proposal returns after revision 8 exists",
          "the manuscript stays unchanged and the reviewer sees a stale-source warning")),
        ("REQ-002", "Restrict context to authorised sources",
         "Context retrieval only includes records from the workspace that made the request.",
         ("two isolated workspaces", "a request is made from one of them",
          "the request contains zero records, titles or excerpts from the other")),
        ("REQ-003", "Validate the proposed research output",
         "Model output is validated against the proposal schema before it is shown or stored.",
         ("the model returns a malformed response", "the workflow validates it",
          "a visible error appears and no accepted records are created")),
        ("REQ-004", "Require author review",
         "A proposal stays pending until its author reviews it; rejection discards it without side effects.",
         ("a validated proposal", "the author has not reviewed it, or rejects it",
          "it remains pending, or the original is preserved and nothing is published")),
        ("REQ-005", "Recover from a lost connection",
         "Requests are idempotent by request ID so retries never duplicate proposals.",
         ("a job that timed out", "the same job is retried",
          "there is one logical proposal with the same request ID")),
    ]
    for i, (rid, title, stmt, (g, w, t)) in enumerate(reqs, 1):
        b.obj(rid, "requirement", title, statement=stmt, kind="functional", priority="must",
              **({"open_questions": ["Does 'authorised' include CORTEX records shared into the workspace, or only Composer's own?"]} if rid == "REQ-002" else {}))
        b.obj(f"AC-{i:03d}", "criterion", f"{rid} acceptance example", given=g, when=w, then=t)
        b.obj(f"TEST-{i:03d}", "test", f"{rid}: {title.lower()}", kind="integration",
              location=f"Composer repository (to be written by the receiving agent): develop_into_research/test_{rid.lower().replace('-', '_')}",
              expected=t)
    b.obj("SVC-001", "service", "Composer selection action", responsibility="Captures the passage, range, manuscript ID and revision; issues a request ID.",
          owning_system="Composer (web/composer)", interface="POST /api/research-requests (proposed)")
    b.obj("SVC-002", "service", "Authorised context retrieval", responsibility="Fetches context for the requesting workspace only.",
          owning_system="CortexServer", interface="GET /api/workspaces/{id}/context (proposed)")
    b.obj("SVC-003", "service", "n8n research workflow", responsibility="Orchestrates retrieval, skill call and validation; idempotent by request ID.",
          owning_system="n8n", interface="Webhook research.develop/v1 (proposed)")
    b.obj("SKL-001", "skill", "Research proposal skill", version="1.0.0 (proposed)",
          input_contract="passage, context excerpts, workspace ID", output_contract="research_proposal/v1 JSON")
    b.obj("MDL-001", "model", "Configurable research model", provider="Local Qwen through Ollama by default",
          selection="Per-task routing; benchmark before choosing a size", fallback="Explicit, per-workspace cloud escalation only")
    b.obj("SVC-004", "service", "Proposal validator", responsibility="Validates model output against research_proposal/v1; rejects malformed output.",
          owning_system="n8n / CortexServer", interface="Deterministic Python or JSON Schema check")
    b.obj("SVC-005", "service", "Author review queue", responsibility="Shows pending proposals with stale-source warnings; accept or reject.",
          owning_system="Composer", interface="Review panel in Composer (proposed)")
    b.obj("TBL-001", "db_table", "research_proposals (proposed)", logical_id="pg:composer_sandbox/composer.research_proposals",
          schema_name="composer", table_name="research_proposals", source="Composer sandbox", illustrative=True,
          description="Illustrative table for proposals. PROPOSED; lives in the disposable sandbox, not in Composer.")
    cols = [("COL-001", "id", "uuid", False), ("COL-002", "request_id", "text", False), ("COL-003", "source_revision", "integer", False),
            ("COL-004", "manuscript_id", "uuid", False), ("COL-005", "status", "text", False), ("COL-006", "payload", "jsonb", True),
            ("COL-007", "passage", "text", False)]
    for sid, name, typ, nullable in cols:
        b.obj(sid, "db_column", f"research_proposals.{name}", logical_id=f"pg:composer_sandbox/composer.research_proposals.{name}",
              data_type=typ, nullable=nullable, source="Composer sandbox", illustrative=True)
        b.link("TBL-001", "has_column", sid)
    b.obj("RQ-001", "question", "Which costs still decide make-or-buy when expertise is cheap?", illustrative=True,
          framing="When access to expertise becomes inexpensive, which costs still determine whether a firm makes or buys a service?",
          passage=PASSAGE,
          assumptions=["Model-provided expertise is cheap enough to change the cost of advice",
                       "Firms can judge the quality of advice they receive"],
          competing_explanations=["Transaction costs of coordination and monitoring remain decisive",
                                  "Firms buy accountability and liability transfer, not knowledge",
                                  "Integration and change management costs dominate the purchase"],
          evidence_gaps=["No data yet on consultancy spend after model adoption",
                         "No measure of how firms price accountability"],
          outline=["Question and scope", "Transaction-cost baseline", "What cheap expertise changes",
                   "Costs that remain", "Evidence needed"],
          citations=[])
    b.obj("DEC-001", "decision", "Where does the research skill run first?", status="open",
          question="Run the research skill on a local Qwen model first, or allow cloud escalation from day one?",
          options=["Local Qwen through Ollama only", "Local first, explicit per-workspace cloud escalation"])
    b.obj("DEC-002", "decision", "Store proposals apart from manuscripts", status="resolved",
          question="Where do proposals live?", options=["Inside the manuscript", "In a separate proposals table"],
          chosen="A separate research_proposals table keyed by request ID; the manuscript is never written.",
          consequences="Manuscript history stays clean; proposals need their own lifecycle.")

    L = b.link
    L("FEAT-001", "derives_from", "OBJ-001"); L("FEAT-001", "requested_by", "STK-001"); L("FEAT-001", "affects", "PRC-001")
    L("STORY-001", "part_of", "FEAT-001"); L("STORY-001", "requested_by", "STK-001")
    for i in range(1, 6):
        r = f"REQ-{i:03d}"
        L(r, "part_of", "FEAT-001"); L(r, "derives_from", "STORY-001")
        L(f"AC-{i:03d}", "demonstrates", r); L(f"TEST-{i:03d}", "verifies", f"AC-{i:03d}")
    L("DEC-001", "part_of", "FEAT-001"); L("DEC-002", "part_of", "FEAT-001"); L("DEC-002", "satisfies", "REQ-001")
    L("RQ-001", "informs", "FEAT-001")
    L("SVC-001", "flows_to", "SVC-002"); L("SVC-002", "flows_to", "SVC-003"); L("SVC-003", "flows_to", "SKL-001")
    L("SKL-001", "flows_to", "MDL-001"); L("MDL-001", "flows_to", "SVC-004"); L("SVC-004", "flows_to", "SVC-005")
    L("SVC-001", "implements", "REQ-001"); L("SVC-005", "implements", "REQ-001"); L("SVC-002", "implements", "REQ-002")
    L("SVC-004", "implements", "REQ-003"); L("SVC-005", "implements", "REQ-004"); L("SVC-003", "implements", "REQ-005")
    L("SKL-001", "implements", "FEAT-001")
    L("REQ-001", "needs_data", "COL-003"); L("REQ-001", "needs_data", "COL-007"); L("REQ-005", "needs_data", "COL-002")
    L("REQ-004", "needs_data", "COL-005")
    L("SVC-003", "writes", "TBL-001"); L("SVC-005", "reads", "COL-003"); L("SVC-005", "writes", "COL-005")
    L("SVC-003", "reads", "COL-003", "inferred", "The workflow probably passes source_revision through unchanged. Not yet confirmed.")
    L("REQ-003", "depends_on", "REQ-005", "inferred", "Validation failures may need a retry path; proposed by reviewing the story.")
    core.add_source_ref(conn, ramon, b.ids["FEAT-001"], {"system": "github", "workspace": "eindbaas-ops", "external_id": "cortex",
                                                       "version": "41d92fa", "url": "https://github.com/eindbaas-ops/cortex",
                                                       "note": "Composer work is uncommitted on the Mac; base revision unverified."})
    core.add_source_ref(conn, ramon, b.ids["RQ-001"], {"system": "composer", "workspace": "example", "external_id": "manuscript-example#0-260",
                                                     "version": "7", "note": "Illustrative passage; not from a real manuscript."})
    X = {  # left-to-right: why → what → how → data/tests
        "OBJ-001": (0, 0), "STK-001": (0, 140), "STK-002": (0, 280), "PRC-001": (0, 420), "RQ-001": (0, 560),
        "FEAT-001": (300, 200), "STORY-001": (560, 200), "DEC-001": (300, 420), "DEC-002": (300, 560),
    }
    for i in range(1, 6):
        X[f"REQ-{i:03d}"] = (840, (i - 1) * 140 - 40)
        X[f"AC-{i:03d}"] = (1120, (i - 1) * 140 - 40)
        X[f"TEST-{i:03d}"] = (1400, (i - 1) * 140 - 40)
    for i, s in enumerate(["SVC-001", "SVC-002", "SVC-003", "SKL-001", "MDL-001", "SVC-004", "SVC-005"]):
        X[s] = (560 + i * 220, 760)
    X["TBL-001"] = (1680, 360)
    for i, (sid, *_r) in enumerate(cols):
        X[sid] = (1960, i * 110 + 40)
    b.pos(X)
    core.save_view(conn, ramon, p["id"], "Requirement chain", "map", {"focus": "REQ-001", "types": ["requirement", "criterion", "test", "db_column", "service"]})
    core.save_view(conn, ramon, p["id"], "Processing path", "map", {"types": ["service", "skill", "model"]})
    return p


def seed_isolated(conn: Connection, auditor: dict, ws: dict) -> None:
    p = core.create_project(conn, auditor, ws["id"], "MGT", "Client management system map",
                            "Map the client's management system (isolated example).", "Confirm control owners.")
    b = Builder(conn, auditor, p)
    b.obj("STK-001", "stakeholder", "Client quality manager (confidential)", role="Owns the management system")
    b.obj("PRC-001", "process", "Supplier onboarding (confidential)", steps=["Request", "Due diligence", "Approval"])
    b.obj("REQ-001", "requirement", "Confidential: supplier records retained seven years", statement="Retain supplier records for seven years.",
          kind="business_rule", priority="must")
    b.link("REQ-001", "affects", "PRC-001")
    b.pos({"STK-001": (0, 0), "PRC-001": (300, 0), "REQ-001": (600, 0)})


def seed_catalog(conn: Connection, ramon: dict, ws: dict) -> None:
    ensure_env()
    src_ex = catalog.create_source(conn, ramon, ws["id"], {
        "name": "Explorer (this application)", "engine": "postgresql", "database_name": os.environ.get("EXPLORER_DB_NAME", "explorer"),
        "dsn_env": "EXPLORER_CATALOG_DSN", "owning_repo": "eindbaas-ops/cortex (explorer/backend/migrations)",
        "description": "Explorer's own PostgreSQL schema, inspected read-only."})
    src_sb = catalog.create_source(conn, ramon, ws["id"], {
        "name": "Composer sandbox (disposable)", "engine": "postgresql", "database_name": "composer_sandbox",
        "dsn_env": "EXPLORER_SANDBOX_DSN", "owning_repo": "eindbaas-ops/cortex (Composer; work uncommitted on the Mac)",
        "description": "Disposable second application schema with the proposed research_proposals table."})
    catalog.create_source(conn, ramon, ws["id"], {
        "name": "CORTEX-like SQLite fixture", "engine": "sqlite", "database_name": "cortex-fixture",
        "dsn_env": "EXPLORER_SQLITE_FIXTURE", "owning_repo": "eindbaas-ops/cortex",
        "description": "Disposable SQLite file for the SQLite adapter. Not the real cortex.sqlite."})
    catalog.inspect_source(conn, ramon, src_ex["id"], "explorer at seed")
    first = catalog.inspect_source(conn, ramon, src_sb["id"], "sandbox observed")
    snap = catalog.load_snapshot(conn, ramon, first["id"])
    content = copy.deepcopy(snap["content"])
    for s in content["schemas"]:
        for t in s["tables"]:
            if t["name"] == "research_proposals":
                t["columns"] = [c for c in t["columns"] if c["name"] != "source_revision"]
                for c in t["columns"]:
                    if c["name"] == "request_id":
                        c["type"] = "uuid"
                t["columns"].append({"name": "source_rev", "type": "integer", "nullable": False, "position": 90})
                t["columns"].append({"name": "reviewed_at", "type": "timestamp with time zone", "nullable": True, "position": 91})
                t["indexes"] = [i for i in t["indexes"] if "source_revision" not in i["definition"]]
    catalog.save_snapshot(conn, ramon, catalog.load_source(conn, ramon, src_sb["id"]), "synthetic: source_revision removed", "synthetic",
                          catalog._norm(content),
                          {"all": "SYNTHETIC. Derived from 'sandbox observed' by removing source_revision, retyping request_id and adding two columns. Not inspected from any database."})


def remove_example_workspace(conn: Connection, actor: dict, workspace_id) -> dict:
    ws = row(conn, "select * from workspace where id=cast(:w as uuid)", w=str(workspace_id))
    if not ws:
        raise ApiError(404, "not_found", "Workspace not found.")
    if core.require_workspace(conn, actor, ws["id"], write=True) != "owner":
        raise ApiError(403, "owner_only", "Only an owner can remove a workspace.")
    if not ws["is_example"]:
        raise ApiError(422, "not_example", "Only example workspaces can be removed this way.")
    execute(conn, "set local explorer.allow_purge = 'on'")
    execute(conn, "delete from evidence where workspace_id=:w", w=ws["id"])
    execute(conn, "delete from baseline_link where baseline_id in (select id from baseline where workspace_id=:w)", w=ws["id"])
    execute(conn, "delete from baseline_object where baseline_id in (select id from baseline where workspace_id=:w)", w=ws["id"])
    execute(conn, "update baseline set supersedes_id = null where workspace_id=:w and supersedes_id is not null", w=ws["id"])
    execute(conn, "delete from baseline where workspace_id=:w", w=ws["id"])
    execute(conn, "delete from workspace where id=:w", w=ws["id"])
    return {"removed": ws["slug"]}


def run(remove: bool = False) -> None:
    ensure_env()
    ensure_sandbox_and_role()
    ensure_sqlite_fixture()
    with tx() as conn:
        sync_registry(conn)
        ramon = ensure_user(conn, "ramon", "Ramon")
        auditor = ensure_user(conn, "auditor", "Client auditor (example)")
        if remove:
            ws = row(conn, "select id from workspace where slug=:s", s=EXAMPLE_SLUG)
            if ws:
                print(remove_example_workspace(conn, ramon, ws["id"]))
            return
        ensure_workspace(conn, "personal", "Personal", "personal", False, [(ramon, "owner")])
        ensure_workspace(conn, "ventures", "Ventures", "venture", False, [(ramon, "owner")])
        fresh = not scalar(conn, "select 1 from workspace where slug=:s", s=EXAMPLE_SLUG)
        ws = ensure_workspace(conn, EXAMPLE_SLUG, "Example · CORTEX products", "research", True, [(ramon, "owner")])
        if fresh:
            seed_composer(conn, ramon, ws)
            seed_catalog(conn, ramon, ws)
            print("Seeded example workspace", EXAMPLE_SLUG)
        from .lab import delta_seed
        if not scalar(conn, "select 1 from workspace where slug=:s", s=delta_seed.SLUG):
            delta_seed.seed(conn, ramon)
            print("Seeded fictional case", delta_seed.SLUG)
        else:
            delta_seed.seed(conn, ramon)  # idempotent: ensures personas and memberships
        iso_fresh = not scalar(conn, "select 1 from workspace where slug=:s", s=ISOLATED_SLUG)
        iws = ensure_workspace(conn, ISOLATED_SLUG, "Example · Isolated client", "client", True, [(auditor, "owner")])
        if iso_fresh:
            seed_isolated(conn, auditor, iws)
            print("Seeded isolated workspace", ISOLATED_SLUG, "(ramon is not a member)")


if __name__ == "__main__":
    run(remove="--remove-example" in sys.argv)
