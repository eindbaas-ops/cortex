# Architecture and decisions

## Shape

```mermaid
flowchart LR
  subgraph Browser["Browser (127.0.0.1:8765)"]
    UI["React 18 + TypeScript + React Flow<br/>Home · Map · Requirements · Data model · Traceability · Review"]
  end
  subgraph API["FastAPI (uvicorn, loopback only)"]
    R["Routes + actor resolution<br/>(X-Explorer-Actor)"]
    C["core.py<br/>access · objects · links · graph · impact · search"]
    S["spec_export.py<br/>readiness · approve · export · diff"]
    E["evidence.py"]
    G["github_preview.py<br/>(preview only)"]
    K["catalog.py<br/>inspect · compare · proposal"]
    A["composer_adapter.py<br/>composer.selection/v1"]
  end
  subgraph PG["PostgreSQL 16 (127.0.0.1:54329, .data/pg)"]
    DB[("explorer<br/>design store")]
    SB[("composer_sandbox<br/>disposable fixture")]
  end
  SQ[("SQLite fixture<br/>.data/fixtures")]
  UI -- "JSON /api" --> R --> C & S & E & G & K & A
  C & S & E & A --> DB
  K -- "explorer_catalog_ro<br/>READ ONLY, pg_catalog only" --> DB & SB
  K -- "mode=ro" --> SQ
  S -- "deterministic MD + JSON" --> X["examples/ · download"]
  X -. "consumed by" .-> AG["coding agent<br/>(AGENTS.example.md)"]
```

The core runs with every integration off. Nothing in the process opens an outbound network connection.

## Data model (migration `0001_core`)

- **Identity and access**: `app_user`, `workspace` (kind personal / research / venture / client, `is_example`),
  `membership` (owner / editor / viewer), `project`.
- **Meaning**: `design_object` (stable ID such as `REQ-003`, type, status, intended/observed, visibility,
  typed JSONB `attributes`, `revision_no`, `lock_version`), `design_link` (typed, directed, own status and
  rationale). Composite foreign keys `(id, workspace_id)` make a cross-workspace link impossible at the
  database level, not only in the API.
- **History**: `object_revision`, `link_revision` (full snapshot per revision, with reason and actor).
- **Geometry**: `node_position` is separate from meaning. Moving a node never creates a revision.
- **Approval**: `baseline` (feature scope, version, reason, approver, scope fingerprint, canonical export,
  `content_sha256`, `supersedes_id`), `baseline_object` and `baseline_link` pin exact `(id, revision_no)`.
- **Evidence**: `evidence` keyed by a content fingerprint, with `simulated`, result, source and attribution.
- **Catalogue**: `catalog_source` (stores the *name* of an environment variable, never a DSN),
  `catalog_snapshot` (normalised JSON metadata).
- **Working state**: `user_project_state` (last view, selection, viewport, last seen), `saved_view`,
  `source_ref`, `audit_event`.

Revisions, baselines and their pins are **append-only by trigger**. An `UPDATE` or `DELETE` raises,
unless a maintenance session sets `explorer.allow_purge` (used only to remove the example workspace).

## Decisions

| # | Decision | Why | Cost / reversal |
|---|---|---|---|
| D1 | Build inside `cortex/explorer/` as an isolated directory | Only repository available with write access; spec forbids new remotes and queues. No shared code, DB or build with the Swift app. | A later move to its own repository is a directory move. |
| D2 | PostgreSQL + FastAPI + SQLAlchemy Core (explicit SQL) + Alembic | Spec §5. Explicit SQL keeps permission predicates visible in every query and makes the catalogue inspector's read-only SQL auditable. | No ORM convenience; queries are longer. |
| D3 | Typed tables for identity/lifecycle/access, JSONB for type-specific fields, validated by JSON Schema in `registry.py` | New object and link types need no migration; core invariants stay relational. | JSONB attributes are not foreign-key checked. |
| D4 | One registry for object types and permitted link types (`registry.py`), synced to the DB at start | UI only offers permitted relationships; server enforces the same table. | Registry changes are code changes. |
| D5 | Optimistic concurrency (`lock_version`) with a 409 that carries both versions | Two tabs or two people never silently overwrite each other. UI offers *Discard mine* / *Apply mine on top*. | Last-write merge is manual. |
| D6 | Baselines pin revisions and store the canonical export with its SHA-256 | Approval is reproducible: regenerating v1 later yields the same bytes, checked and shown as *Reproduced*. | Exports are stored twice (pins + bytes), by design. |
| D7 | Approval requires a reason and the scope fingerprint the reviewer saw | Refuses approving a scope that changed after review, and refuses re-approving an unchanged scope. | One extra round trip. |
| D8 | Deterministic export: sorted keys, stable ordering by stable ID, LF, no timestamps except the approval's own | Byte-identical regeneration; JSON validated against `schemas/approved-spec.v1.schema.json`. | — |
| D9 | Private objects are omitted from exports and counted (`omitted_private`) | An export never leaks private material, but the reader knows something was left out. | — |
| D10 | Evidence idempotent by fingerprint; whole import rejected on any unknown or mismatched ID | Running the same import twice gives one record; partial imports cannot corrupt coverage. | A single bad row blocks the batch, deliberately. |
| D11 | Impact analysis is bounded BFS (depth 6, 250 nodes) over declared propagation rules, stopping at feature/objective/stakeholder | Answers are explainable (each hit carries its path) and never explode. `flows_to` is not followed and is listed under *unknowns*. | Can under-report through unmodelled paths. |
| D12 | Catalogue inspection uses a dedicated login role with `CONNECT` and schema `USAGE` only, runs in a `READ ONLY` transaction with a 5 s statement timeout, and reads `pg_catalog` only (plus `alembic_version`, granted explicitly) | Spec: never DDL, never sample rows, never store credentials. A test proves the role cannot write or `SELECT` from user tables. | Needs the role to be created per inspected database. |
| D13 | Local actor via `X-Explorer-Actor` header, defaulting to `ramon` | The app is single-machine and loopback-bound; the spec required server-side workspace enforcement, which is in place for every route. | **Not authentication.** Anyone on the machine can choose a user. See limitations. |
| D14 | Hash routing and server-stored user state | Deep links (`#/p/CMP/map?sel=REQ-003`) survive restarts; reopening lands where you left off. | — |
| D15 | Undo is client-side for the current session (create, move, edit, link) | Cheap and predictable. Server history stays the source of truth. | Undo does not survive a reload. |
| D16 | Phase 2 lives in the same app and database, in `lab/`, `library.py` and `model_formats.py`, with one additive migration (`0002_context_lab`) | Ramon asked to extend the running build, keep its data and start command, and not switch stacks. | The downgrade drops Phase 2 tables and lab records only. |
| D17 | Retrieval is deterministic BM25 plus controlled-vocabulary expansion. It is offline, has no embeddings and makes no paid calls. | The core lab must run without accounts, and every ranking can be explained line by line. A vocabulary concept counts as one unit of meaning, weighted at least as much as the rarest word. | Weaker on paraphrase than embeddings. An adapter can replace it behind `retrieve()`. |
| D18 | The system abstains when evidence is thin (coverage < 0.48) or when two in-force sources disagree and neither is marked authoritative | A wrong answer costs more than no answer. The conflict tells the learner what to fix. | Some answerable questions abstain until metadata is fixed, by design. |
| D19 | Restricted visibility with per-object grants, enforced in SQL (`visible_sql`). Hidden IDs inside visible records are redacted (`redact_refs`). A cached answer that quotes a hidden record is withheld. | The leak probe found real leaks through navigation trees and cached answers. Redaction at the read path closes them for every route. | Redaction can make a visible record read oddly ("[restricted]"). |
| D20 | The held-out answer key lives in schema `lab_key`, which retrieval never queries. It is owner-only over the API. | Evaluation must not be gameable by the system under test. | The key is fixed per case. Adding questions is a code change. |
| D21 | Learning records (attempts, events, sessions) are separate tables with no path to approvals | Spec: a completed exercise can never approve a policy. A test proves it. | — |
| D22 | Ingestion connectors replay fixtures and are marked `simulated`. The webhook endpoint is real and local, and its input is treated as untrusted. | No live accounts or queues. Behaviour (idempotency, revisions, conflicts, rate limits, revoked credentials, unmapped permissions) is still exercised for real. | Real connectors are future adapters. |
| D23 | The model library stores models as `library_model` objects with source text, a normalised structure, revisions, an append-only approval pinned to a revision, and the original file kept verbatim | One registry, stable IDs, and history and permissions reused from Phase 1. Imported originals stay byte for byte. | Large models live in JSONB. Diagrams use an app-specific layout, not Mermaid.js. |
| D24 | Several perspectives are generated from one normalised structure (nodes, edges, attributes). Generated models can be refreshed from live entities, and a refresh with no changes does not make a revision. | Ramon's ask: many views of the same entities, no duplicated objects. | Formats with no structure mapping (draw.io, PlantUML) are not imported yet. |
| D25 | The agent API serves only approved revisions, as `explorer.model/v1` with a JSON Schema | Agents consume what was signed off, not drafts. The catalogue shows "changed since approval". | Agents need a new approval to see new edits. |
| D26 | The MCP server is a thin stdio adapter over the same functions, acting as a named local identity, and is read-only | The lab runs without MCP. Parity with the API is tested. | No MCP write tools, deliberately. |
| D27 | The transfer scenario is a second project (FOB) in the same practice workspace, with its own key and no hints | It reuses the personas and permissions, and skills count across both projects. | Reset rebuilds both projects together. |

## Request path and permissions

Every route resolves the actor, then calls `require_workspace(conn, actor, ws, write=…)` before touching
data. Reads, writes, search, neighbourhood, impact, export, evidence import and catalogue inspection all go
through it. A missing membership returns `403 access_denied` with no detail about the target; viewers get
`403 read_only`. Search and traversal filter by membership inside the SQL, so results from another
workspace never reach the process.

## Front end

Single page, hash routes. `Project.tsx` owns selection, undo and persisted state; views are independent
components over one graph payload. The inspector is a right panel above 1280 px and an overlay below it,
which keeps iPad portrait and landscape usable. Keyboard: `1`–`5` views, `[`/`]` panels, `N` new, `F` fit,
`.` focus, `⌘K` search, `⌘S` save, `⌘Z` undo, `Esc` close.
