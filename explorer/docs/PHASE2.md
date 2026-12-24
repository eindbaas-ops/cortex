# Phase 2 operator guide: context lab, model library, handover

Everything in the practice cases is fictional and synthetic. Learning records never approve anything.
Local identities are a simulation, not authentication. Nothing here reaches a network service.

## Commands

Run every command from `explorer/`. On Ramon's Mac, ports 8765 and 54329 are taken, so prefix each command with
`EXPLORER_PORT=8790 EXPLORER_PG_PORT=54339`.

| What | Command |
|---|---|
| Start (migrates, seeds missing examples, serves UI and API) | `scripts/explorer start` then open http://127.0.0.1:8765 (Mac: http://127.0.0.1:8790) |
| Test (57 backend tests on a throwaway database) | `scripts/explorer test` |
| Backup | `scripts/explorer backup` → `.data/backups/explorer-<time>.dump` |
| Roll back, preferred | `scripts/explorer restore <dump>` then check out the matching commit, then `start` |
| Roll back, schema only | `scripts/explorer downgrade 0001_core` (drops Phase 2 tables and lab records; Phase 1 data stays) |
| Shut down | `scripts/explorer stop` |
| MCP server (stdio, read-only) | `scripts/explorer mcp [identity]` (default `svc-support-agent`) |
| n8n-style webhook demo (offline) | `scripts/explorer ingest-demo` (API must be running) |

Pre-Phase-2 commit: `45983f1`. Phase 2 commits on `claude/project-thread-p0ejfq`: `3090164`, `6101cb8`,
`445a43b` and later.

## Migration notes

- `0002_context_lab` only adds tables, columns and constraints. It changes no existing row.
- It adds the knowledge and modeling families, restricted visibility and grants, passages, retrieval runs,
  saved answers and comparisons, attempts, lab events, ingestion fixtures, onboarding sessions, model
  approvals and layouts. It also adds the `lab_key` schema, which holds the held-out answer key and which
  retrieval never reads.
- On start, the seed adds the Delta workspace (`example-delta`) with two projects, **DPS** (emergency repairs)
  and **FOB** (access-fob transfer). It adds them only if they are missing and never overwrites your edits.
- **Reset the case** (Practice, owner only) rebuilds only `example-delta`. Both projects and every practice
  attempt in them are deleted. Other workspaces are untouched.
- The downgrade was tested on a seeded database by `tests/test_migrations.py` and by hand on a copy of a used
  database. After a downgrade-then-upgrade, the Delta case is partial, so press **Reset the case**. Restoring
  a backup avoids that.

## What is where

| Area | Where in the UI | Main code |
|---|---|---|
| Vocabulary (labels, facets, broader/related, merge) | Project › Vocabulary | `lab/vocab.py`, `LabViews.tsx` |
| Sources, authority, supersession, grants, claims | Project › Sources | `lab/sources.py` |
| Ingestion (preview, sync, retry, rate limit, revoke, webhook) | Sources › Ingestion | `lab/ingest.py` |
| Quality, access matrix, leak probe, rules | Project › Governance | `lab/quality.py`, `lab/governance.py` |
| Role-filtered retrieval, compare, saved answers, evaluation | Project › Retrieval | `lab/retrieval.py`, `lab/evaluation.py` |
| Exercises, skills and evidence, onboarding, case-study export, scale test | Project › Practice | `lab/exercises.py`, `lab/portfolio.py` |
| Model library (catalogue, perspectives, editing, approval) | Top bar › Model library; Project › Models | `library.py`, `model_formats.py`, `Library.tsx` |
| Agent API | `GET /api/agent/models`, `/api/agent/models/{project}/{id}`, `/api/agent/specs/{project}` | `routes_lab.py` |
| Requirement → source → schema → test → approved spec | Traceability, select a requirement | `library.trace_chain` |

The views a project shows depend on its content. The lab views appear only in the Delta workspace.
Requirements and Trace appear only when the project has requirements, and Data only when it has tables.
**Guided mode** (bottom left) adds goal, worked example, task, hints and checks above the lab views.

## Model library: what is operational

Each type below was implemented and then tested by round-trip, perspectives and export.

| Model type | Import / edit formats | Generated from live entities | Perspectives |
|---|---|---|---|
| ER diagram | Mermaid ER, SQL DDL, JSON graph | tables and columns | diagram, table, Mermaid, SQL, JSON |
| PostgreSQL schema | SQL DDL | latest catalogue snapshot | diagram, table, SQL, Mermaid, JSON |
| Process flow / decision tree | Mermaid flowchart, JSON graph | processes; policies and thresholds | diagram, steps, table, Mermaid, JSON |
| Software architecture | Mermaid flowchart, JSON graph | services, skills, data read and written | diagram, matrix, table, Mermaid, JSON |
| Ontology / taxonomy | JSON graph | objects and relations; concepts | diagram, tree, matrix, table, SKOS Turtle, JSON |
| Traceability | (generated only) | features → tests → implementations | matrix, diagram, table, JSON |
| n8n workflow | n8n JSON (original kept byte for byte) | — | diagram, steps, table, original, JSON |
| Agent workflow | JSON graph, Mermaid flowchart | — | diagram, steps, table, Mermaid, JSON |
| API contract | OpenAPI JSON (original kept) | — | diagram, table, original, JSON |

- Every model has a stable ID (`MOD-nnn`), kind, revision, owner and provenance. It also records links to the
  objects it models, its dependencies, the requirements it serves, and an append-only approval pinned to a
  revision.
- An imported original is never rewritten. Edits create a new revision, and the original file stays
  downloadable.
- Visual editing means drag, automatic layout and saving the layout. Content edits go through the source
  editor or the structure (JSON) editor. Both are validated, and a parse error reports its line number.
- Agents get the **approved** revision only, in format `explorer.model/v1` (`schemas/model.v1.schema.json`).
  When a model changed after approval, agents still get the approved revision, and the catalogue says
  "changed since approval".
- Mermaid perspectives are drawn by the bundled Mermaid library, with the text one click away. The **diagram**
  perspective keeps the app's own deterministic layered layout.
- Not implemented: draw.io, PlantUML, BPMN XML and YAML OpenAPI.

## Fixtures, simulations and what is unverified

- **Synthetic:** both practice cases, all personas, the scale workspace, and every ingestion connector. The
  connectors replay fixtures and are marked `simulated: true`.
- **Real and local:** retrieval, permissions, redaction, evaluation, the leak probe, the webhook endpoint, the
  MCP server on stdio, model parsing and generation, and approvals.
- **Unverified:**
  - The n8n example workflow has not been run in a real n8n.
  - The MCP server has not been connected to a desktop MCP client; parity was tested in-process, 12 of 12.
  - Generated SQL was executed only inside a rolled-back transaction in a scratch schema.
  - The tablet layout was checked in emulation (iPad, landscape), not on a device.
- **Not authentication:** the identity selector is labelled "simulation". A sign-off is a local record, not
  an organisational approval.

## Continuation note (if this work is picked up cold)

Branch `claude/project-thread-p0ejfq`; all work is committed and pushed. 57 tests pass. Open items, in order:

1. Model diagrams: add node and edge creation directly on the canvas. Today content changes go through the
   source or structure editor.
2. Add draw.io and PlantUML import, keeping the original the same way n8n and OpenAPI originals are kept.
3. Run `examples/n8n/delta-ingest-demo.json` in a local n8n, then record the result in VERIFICATION.md.
4. Connect `scripts/explorer mcp` to a desktop MCP client and repeat the parity test there.
5. Real authentication would replace the actor header (ARCHITECTURE D13). This is required before anyone
   other than Ramon uses the app.

## The first 30-minute practice session you can run yourself

Open the app, choose **Ramon** in the top right, and keep **Guided mode** on.

1. **Minutes 0–3:** On Home, open **Continue practice**. It takes you to *Find the authoritative
   emergency-repair rule* in the DPS project. Read Goal and Situation, then press **Start this exercise**.
2. **Minutes 3–8:** Go to **Retrieval**, pick the *Operations persona* next to "as", and ask `spoedreparatie`.
   Every question is saved as a run. The answer says €2,500 and cites SRC-002, the 2024 PDF. The grey line
   under each passage explains why it ranked where it did.
3. **Minutes 8–13:** In **Sources**, put SRC-001 next to SRC-002. SRC-001 §5 says which document it replaces.
   Note that SRC-005 is a copy and SRC-003 is a chat claim.
4. **Minutes 13–16:** In **Vocabulary**, open CON-001 *Emergency repair* and add `spoedreparatie` as a Dutch
   label. Ask again in Retrieval. The answer now **abstains**, because two in-force sources disagree. That is
   progress.
5. **Minutes 16–21:** In **Sources**, set SRC-001's authority to *authoritative*. Set SRC-002 to *superseded*
   with "in force until" 2026-08-31. Link SRC-001 *supersedes* SRC-002. Ask again: €5,000 from SRC-001.
6. **Minutes 21–24:** Open **Retrieval › Compare**, pick the first and last runs, add a note and **Save
   comparison**. Then set "in force on" to 1 June 2025 and ask "What is the property manager limit for an
   emergency repair?": the old €2,500 rule still answers for its
   own period.
7. **Minutes 24–28:** Open **Practice** and press **Check my work**; all six checks should pass. Write the
   rationale: why SRC-001 is authoritative, why abstaining was better than a wrong answer, and what risk
   remains (the copy, the chat exception).
8. **Minutes 28–30:** Open **Retrieval › Evaluation** and **Run evaluation**. If you ran one before step 4,
   compare the two runs: Q02, Q03 and Q12 move from failing to passing, and nothing regresses.

Next time, open the **FOB** project and do the transfer exercise without hints. A replacement fob costs €40,
residents say "druppel", and the support assistant must never see the resident register.
