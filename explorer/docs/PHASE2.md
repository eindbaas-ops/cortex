# Phase 2 operator guide: context lab, model library, handover

Everything in the practice cases is fictional and synthetic. Learning records never approve anything.
Local identities are a simulation, not authentication. Nothing here reaches a network service.

## Commands

Run every command from `explorer/`. On Ramon's Mac, ports 8765 and 54329 are taken, so prefix each command with
`EXPLORER_PORT=8790 EXPLORER_PG_PORT=54339`.

| What | Command |
|---|---|
| Start (migrates, seeds missing examples, serves UI and API) | `scripts/explorer start` then open http://127.0.0.1:8765 (Mac: http://127.0.0.1:8790) |
| Test (on a throwaway database) | `scripts/explorer test` |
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

Each type was implemented and then tested on import, perspectives, edit and export (`tests/test_model_library2.py`,
`tests/test_library.py`).

| Model type | Draw and edit | Also reads (original kept) | Generated from project records |
|---|---|---|---|
| ER diagram, PostgreSQL schema | SQL DDL, Mermaid ER, JSON graph | | tables and columns; latest catalogue snapshot |
| Process flow, decision tree | Mermaid flowchart, JSON graph | BPMN 2.0, draw.io, PlantUML | processes, features and concepts that describe a flow; policies and thresholds |
| Software architecture | Mermaid flowchart, JSON graph | draw.io, PlantUML | services, skills, data read and written |
| Ontology, taxonomy | JSON graph | RDF Turtle (OWL, SKOS) | objects and relations; concepts |
| Capability map, strategy map | Mermaid flowchart, JSON graph | draw.io, PlantUML | flow groups; goals and what serves them |
| Traceability | generated only | | features, tests, implementations |
| n8n workflow, agent workflow | agent: Mermaid flowchart, JSON graph | n8n JSON | |
| API contract, JSON Schema | | OpenAPI JSON and YAML, JSON Schema | |

- **Draw** adds, connects, renames and removes elements, edits columns, and has undo. Every action is also in the
  list beside the canvas, for keyboard and screen reader. Saving asks for a reason and makes a new revision.
- **Editable copy** turns a generated or imported model into one you can draw on. The original stays as it was.
- **History** compares two revisions by element and by line. **Details** holds owner, requirements and dependencies.
- **Model library › Coverage by project** shows which kinds of model each project has and lacks.
- SQL edits keep defaults, checks, foreign-key actions, indexes and types. If saving would lose something, the save
  is refused with the reason. Comments inside a source are not carried over by a drawing; earlier revisions keep them.
- Only a person who owns the workspace can approve. An agent or a simulated identity gets `approver_only`.
- Agents get the **approved** revision only, as `explorer.model/v1`. While a newer revision waits, they keep
  getting the approved one.
- Read-only on purpose: draw.io, PlantUML, BPMN, Turtle, n8n, OpenAPI and JSON Schema are not written back in their
  own format, except ontologies, which export as Turtle. PlantUML activity diagrams and `!include` are refused.

## Optional local models (off by default)

Add to `local.env` and restart. Both use Ollama on this computer; other addresses are refused.

```
EXPLORER_EMBED_MODEL=bge-m3        # lists passages closest in meaning, and scores them in Evaluation
EXPLORER_LLM=ollama                # answers "Ask" with a local model instead of Claude
EXPLORER_LLM_MODEL=qwen3.5:9b-q4_K_M
```

The deterministic answer never uses the embedding results. Permissions are applied first, so a restricted passage
never reaches a model. Without Ollama everything else works the same.

## Capability matrix (2026-12-31)

| Requirement | State | Evidence |
|---|---|---|
| Registry: stable IDs, types, versions, owner, provenance, dependencies, requirements | working | `library.py`, `test_library.py` |
| Visual, structured and source editing, layout, import, export | working | `ModelCanvas.tsx`, `layout.ts`, `test_model_library2.py` |
| Portfolio catalogue and coverage | working | `/api/library`, `/api/library/coverage` |
| Agents read approved versions only | working | `/api/agent/models`, MCP `get_model` |
| Modules 01 to 12 and the transfer case can be finished in the app | working | `test_practice_all.py` completes every one |
| Policy change reaches answers, claims and saved answers | working | `test_08_policy_change_reaches_answers` |
| Held-out evaluation with human judgement | working | 22 questions; judgement refused for agents |
| Works with outside network blocked | working | full test run under a network-denying sandbox |
| n8n demonstration workflow | unverified | parsed and replayed offline; never run in n8n (not installed here) |
| Hosted Slack, Gong, Drive, Notion | fixture only | connectors marked `simulated` |
| Observed onboarding with a real participant | missing | needs a consenting person |
| Real authentication | missing | the identity selector is a simulation |

## Fixtures, simulations and what is unverified

- **Synthetic:** both practice cases, all personas, the scale workspace, and every ingestion connector.
- **Real and local:** retrieval, permissions, redaction, evaluation, the leak probe, the webhook endpoint, the MCP
  server, model parsing and generation, and approvals.
- **Unverified:** the workflow in a real n8n; a physical tablet (checked at 820 pixels wide in emulation); any
  organisation's real content.
- **Not authentication:** a sign-off is a local record, not an organisational approval.

## Update and rollback for this version

No migration. Two new Python packages: `pyyaml` and `rdflib`.

1. `scripts/explorer backup`, then `scripts/explorer stop`
2. `git fetch` and check out the new commit, then `scripts/explorer setup` and `scripts/explorer start`
3. Roll back: `scripts/explorer stop`, check out `f2aea93`, `scripts/explorer setup`, `scripts/explorer start`. The older
   version opened a database holding the new models without errors. For the data as it was, `scripts/explorer restore <dump>` first.

## Continuation note

Everything above is committed on `claude/explorer-model-library`. Next, in order:

1. Run `examples/n8n/delta-ingest-demo.json` in a local n8n and record the result here.
2. Do one observed onboarding session with a consenting person (Practice › Onboarding).
3. Real authentication (ARCHITECTURE D13), needed before anyone else uses the app.

Check the state with `scripts/explorer test`.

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
