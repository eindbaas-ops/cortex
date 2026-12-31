# Ontology Explorer (provisional name)

A local, private workspace for designing software and mapping a business: project maps, requirements,
decisions, a schema catalogue and traceability, with immutable approved specifications that a coding
agent can consume. First real project: **Composer / Develop into research** (seeded as a removable example).

The product name is configurable: `EXPLORER_PRODUCT_NAME="…" scripts/explorer start`.

This directory is self-contained. It does not touch the Swift CORTEX app, its SQLite database or its build.

## Run it

Requirements: PostgreSQL 16+ server binaries (macOS: `brew install postgresql@16`), Python 3.11+, Node 20+.

```bash
cd explorer
scripts/explorer setup      # venv + Python deps, npm install, build the UI (once)
scripts/explorer start      # disposable PostgreSQL on 127.0.0.1:54329, migrations, seed, API+UI
open http://127.0.0.1:8765
scripts/explorer test       # backend tests against a separate throwaway database (explorer_test)
scripts/explorer stop       # stops the API and PostgreSQL
scripts/explorer status
```

Everything binds to `127.0.0.1`. Data lives in `explorer/.data/` (git-ignored): the PostgreSQL cluster,
logs, backups and a SQLite fixture. Nothing private or secret is committed.

| Command | What it does |
|---|---|
| `scripts/explorer migrate` | Apply Alembic migrations (`backend/migrations/versions/`) |
| `scripts/explorer backup [file]` | `pg_dump -Fc` of the Explorer database (default `.data/backups/`) |
| `scripts/explorer restore <file>` | Stop the API, recreate the database from a dump; then `start` |
| `scripts/explorer reset` | Stop everything and delete `.data/` (all local Explorer data) |
| `scripts/explorer downgrade <rev>` | Roll the schema back (`0001_core` = before Phase 2); restore a backup for data |
| `scripts/explorer mcp [identity]` | Read-only MCP server on stdio, acting as a local identity |
| `scripts/explorer law starter` | Load the first laws (Awb, Wahv, tax, benefits, GDPR and more); see docs/LAW.md |
| `scripts/explorer ingest-demo` | Post the n8n example items to the local webhook (offline) |
| `python -m ontology_explorer.seed --remove-example` | Remove the example workspace (also a button on Home) |

Ports: `EXPLORER_PORT` (default 8765), `EXPLORER_PG_PORT` (default 54329). For UI development,
`cd frontend && npm run dev` serves on 5173 and proxies `/api` to 8765.

## Using it

- **Home**: spaces (Research, Ventures, Clients, Personal), project tiles with a miniature of the real map,
  last change and next decision, quick capture, **Resume**.
- **Project** (`1`–`5`): Project map, Requirements, Data model, Traceability, Review. Left: navigation,
  purpose, saved views, changes since your last visit. Right: inspector. `[` and `]` collapse the panels.
- **Map**: `N` add, drag between handles to connect (only permitted relationships are offered), `F` fit,
  `.` focus on neighbours, expand by relationship type, **Tidy unplaced** (never moves a node you placed),
  `⌘Z` undo, **Save view**. Click an edge to see its direction, meaning, evidence and status.
- **Map as Mermaid**: the **Canvas / Mermaid** switch above the map draws the same objects with Mermaid's automatic
  layout. Filters, focus and selection carry over; click a node or a line to open it in the inspector. Choose the
  direction or one relationship type, read the Mermaid text, or download `.mmd` or SVG. Dashed lines are inferred,
  and a concept hierarchy is drawn from broad to narrow. `?visual=mermaid` in a link opens it. Drawing happens in
  the browser with the bundled library; nothing is sent anywhere.
- **Inspector**: definition fields, acceptance criteria, links, sources, evidence, baselines, history with
  field diffs, and **What would a change here affect?** `⌘S` saves. Edit conflicts show both options.
- **Review › Approvals**: readiness checks, approve with a reason, export Markdown/JSON, diff against the
  draft, GitHub engineering request preview, evidence import.
- `⌘K` searches titles, stable IDs and schema objects across workspaces you belong to.
- Deep links: `#/p/<project>/<view>?sel=<object>` or `?link=<link>`.
- **Acting as** (top right) switches the local user; the server enforces workspace membership.

**Phase 2** adds a context-engineering lab on a fictional case (vocabulary, sources, governance, role-filtered
retrieval, held-out evaluation, guided practice with a transfer scenario) and a **Model library** (ER and
PostgreSQL, process flows, architecture, ontologies, capability and strategy maps, traceability, n8n and agent
workflows, API contracts), drawn on a canvas, generated from records or imported, with
an agent API for approved models. Operator guide and first practice session: [docs/PHASE2.md](docs/PHASE2.md).

**Law** (`#/law`): Dutch and EU law from the official open data, readable as it stood on any date, with its history and
the decisions that cite it: [docs/LAW.md](docs/LAW.md).

**Real material** (your own repositories, folders, CORTEX writing, real test runs, Claude through MCP): [docs/REAL.md](docs/REAL.md).

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md),
[docs/VERIFICATION.md](docs/VERIFICATION.md) and [docs/EXTENSIONS.md](docs/EXTENSIONS.md).
