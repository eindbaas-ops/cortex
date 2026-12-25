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
EXPLORER_OWNER=ramon                                                # this machine is yours: no person switcher
EXPLORER_LLM=claude-code                                            # or anthropic, or off
EXPLORER_PORT=8790
EXPLORER_PG_PORT=54339
EXPLORER_FOLDER_ROOTS=/Users/you/Developer:/Users/you/Documents   # folders the connectors may read
EXPLORER_DESK_URL=https://desk.example/desk                         # shown as "Editorial desk" in Writing
# CORTEX_DB=/path/to/cortex.sqlite   # only if not at ~/Library/Application Support/Cortex/cortex.sqlite
```

## Owner mode

With `EXPLORER_OWNER` set, the Explorer acts as you, labelled "you · this Mac", and the identity switcher is gone.
The fictional practice personas are still there under **Practice and examples** at the bottom of Home. They can only
see the example workspaces, and **Back to my work** returns you. Home leads with your own projects and Writing; the
practice material sits in that collapsed shelf and is not deleted.

## Built-in Claude

- **Ask Claude** (Retrieval → Ask): Claude answers from the passages you may read, with references. A reference it
  was not given is dropped and reported.
- **Draft requirements with Claude** (select a component that was read from code): Claude reads the component's
  code and proposes requirements with acceptance criteria, linked to the component and to the real tests that check
  them. They appear under **Review → Drafts to accept**; nothing counts until you accept it.

`EXPLORER_LLM=claude-code` runs the Claude Code signed in on this machine, with its tools and MCP servers switched
off. No API key, and it counts toward that Claude plan's usage. `EXPLORER_LLM=anthropic` uses the Anthropic API
instead (`pip install anthropic`, then `ant auth login` or ANTHROPIC_API_KEY), billed per use. `EXPLORER_LLM_MODEL`
picks the model (default `claude-opus-5-6`). Claude runs only when you click; nothing runs in the background.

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

## Formal logic for ideas

Propositions (plain words plus a formula) and arguments live in any project; the argument carries the verdict of a
real solver (Z3): **follows**, **does not follow** with a countermodel, **premises contradict each other**, or
**undecided**. Select an argument and press **Check again** after editing a formula. Notation: `forall x. P(x) -> Q(x)`,
`exists y. Owns(ann, y)`, `~`, `&`, `|`, `->`, `<->`, `a = b`; predicates capitalised, individuals lower-case.

## Your writing

Kept out by default: the Writing view and the Home strip are hidden, and nothing from CORTEX manuscripts is ever
copied into the Explorer. `EXPLORER_WRITING=on` shows the read-only stage board again.

## Claude through MCP

```
scripts/explorer grant ventures claude-agent editor
scripts/explorer mcp --write claude-agent      # stdio server for Claude Code or Claude Desktop
```

| Mode | Tools |
|---|---|
| Read | `list_projects`, `find`, `trace`, `search`, `get_record`, `follow_relations`, `list_models`, `get_model` |
| Logic (no data written) | `check_argument`, `check_consistency`, `review_queue` |
| `--write` adds | `create_project`, `propose_object` (requirements, criteria, stories, decisions, questions, concepts, claims, propositions), `propose_link`, `record_argument` |

- Every proposal arrives as *proposed*, by "Claude (agent)". You accept or reject it in the Explorer.
- The agent can never approve anything.
- Without `--write`, the server is read-only.

Connect it to Claude Code:

```
claude mcp add --scope user ontology-explorer -- /path/to/explorer/scripts/explorer mcp --write claude-agent
```

## Pieces (editing and publishing on Convergency)

`#/pieces` shows Composer's Pieces page in a frame, for the owner only. Editing and publishing happen in Composer;
CORTEX holds the desk's key. The browser keeps the two apart: the Explorer cannot read the text and stores nothing.
It needs CORTEX running, a browser that was paired with Composer once, and the Explorer on `127.0.0.1:8790`, the only
address Composer lets itself be framed by. `EXPLORER_COMPOSER_URL` changes where Composer is looked for.
