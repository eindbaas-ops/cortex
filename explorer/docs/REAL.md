# Working on real material

The practice workspace (`example-delta`) is a simulation. Everything below works on real things on your machine.

## What is real, what is simulated

| Real | Simulated |
|---|---|
| Storage, permissions, search, evaluation, approvals, model import | The practice cases DPS and FOB |
| Folder connector: Markdown and text from a folder on this machine | The Slack, Gong, Drive and Notion connectors |
| Codebase reader: components, tests, database schema and docs from a repository | The identity selector (there is no sign-in) |
| Test runs: real `CortexSelfTest` output recorded against the tests | The GitHub handoff, which only previews |
| Writing: CORTEX's manuscripts, read-only | |
| MCP: Claude reads the model and proposes drafts | |

## Machine settings

Put them in `explorer/local.env`, which is git-ignored. Every `scripts/explorer` command reads it, and a variable already set in the shell takes precedence.

```
EXPLORER_PORT=8790
EXPLORER_PG_PORT=54339
EXPLORER_FOLDER_ROOTS=/Users/you/Developer:/Users/you/Documents   # folders the connectors may read
EXPLORER_DESK_URL=https://desk.example/desk                         # shown as "Editorial desk" in Writing
# CORTEX_DB=/path/to/cortex.sqlite   # only if not at ~/Library/Application Support/Cortex/cortex.sqlite
```

## Specify a real codebase

Use Project → Sources → Connect and sync → **Read a repository**, or `POST /api/projects/{id}/codebase/sync {"path": "...", "docs": true}`.

- Each Swift target, web app and extension becomes a component. Tests become test objects, and the SQLite schema, replayed from the `migrateToV<n>` blocks, becomes tables and columns. Docs become approved sources.
- Every object is marked *observed* and carries a `code_ref` with its file, line and commit. A later sync updates what changed and retires what disappeared.
- The sync never overwrites wording that a person wrote.
- The repository is only read. Git is run with `--no-optional-locks`, so even `git status` leaves the index alone.

Record a real test run with **Record a test run**, or `POST /api/projects/{id}/test-runs {"output": "...", "commit": "..."}`. Each `✓ name` and `✗ name` line updates the matching test's `last_run`.

## Writing

The **Writing** item in the top bar shows each piece in CORTEX by stage: Drafting, In review, Approved, Awaiting confirmation, Live and Revised. Each piece lists the ideas and sources it is linked to.

- **Open in Composer** opens the piece in your local Composer.
- **Editorial desk** opens the desk.
- The CORTEX database is opened read-only (`mode=ro`). Approval stays in CORTEX, and publishing stays on the desk.
- Only an owner of a real workspace sees this view.
- Pieces that were submitted straight to the desk, rather than through CORTEX, appear on the desk only.

## Claude through MCP

```
scripts/explorer grant ventures claude-agent editor
scripts/explorer mcp --write claude-agent      # stdio server for Claude Code or Claude Desktop
```

| Mode | Tools |
|---|---|
| Read | `list_projects`, `find`, `trace`, `search`, `get_record`, `follow_relations`, `list_models`, `get_model` |
| `--write` adds | `propose_object` (requirements, criteria, stories, decisions, questions, concepts, claims) and `propose_link` |

- Every proposal arrives as *proposed*, by "Claude (agent)". You accept or reject it in the Explorer.
- The agent can never approve anything.
- Without `--write`, the server is read-only.

Connect it to Claude Code:

```
claude mcp add --scope user ontology-explorer -- /path/to/explorer/scripts/explorer mcp --write claude-agent
```
