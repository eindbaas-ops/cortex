# CORTEX: Personal Strategic Operating System

A native, local-first macOS workspace for entrepreneurial exploration, market intelligence,
knowledge management and strategic execution. It's SwiftUI on top of SQLite, with no cloud and no accounts.

## Run it

```bash
scripts/bundle.sh             # builds build/Cortex.app (release, ad-hoc signed)
open build/Cortex.app
scripts/bundle.sh --install   # also installs ~/Applications/Cortex.app and ~/.local/bin/cortex
swift run CortexSelfTest      # test suite
```

This needs only the Xcode **Command Line Tools** (Swift 6). Full Xcode isn't required. You can also open
`Package.swift` in Xcode.

Data lives in `~/Library/Application Support/Cortex/cortex.sqlite`. To point the app or the
CLI at a different database, set `CORTEX_DB=/path/to/file.sqlite`.

## What's in the MVP

| Area | Record kinds |
|---|---|
| Inbox | Note: anything not yet categorised |
| Strategy (Dashboard) | Objective, Project, Action |
| Opportunity register | Opportunity, Organisation, Industry Challenge, Market Consultation, Tender |
| Knowledge capture | Idea, Research Finding, Insight |
| Venture management | Venture, Hypothesis, Value Proposition, Experiment, Decision |
| Learning tracker | Course, Certification, Competency |

- **Dashboard**: next actions sorted by urgency, deadlines in the next 45 days, objectives
  with progress from connected work, active projects, the opportunity/tender pipeline, the inbox,
  running experiments, learning in progress and recent changes.
- **Rapid capture** works from the dashboard field, from ⌘K anywhere in the app, or from the menu-bar icon.
  The syntax is `kind: title #tag !1-3 due:YYYY-MM-DD`, and the first line is the title. Without a prefix,
  the text lands in the Inbox.
- **Categorise later**: every record can change kind at any time (editor, or the right-click → Move to menu).
  Statuses carry over when they're compatible. Fields from the old kind are kept.
- **Relationships**: any record can be connected to any other record with a typed relation (supports, part of,
  involves, validates, informs, blocks, related). Connections show from both ends. The *Unconnected*
  list surfaces records that still need associating.
- **Search**: SQLite FTS5 with prefix matching over titles, notes, fields and tags. Filters:
  `#tag` and `kind:tender`, e.g. `quay #infrastructure kind:tender`.
- **Tags**: from the editor, from capture, or from inline `#tags` in imported notes. Tags appear in the sidebar.
- **Obsidian interop** (File menu ⇧⌘E / ⇧⌘I):
  - Export writes `<Area>/<Kind>/<Title>.md` with Obsidian properties (YAML frontmatter) and
    `[[wikilinks]]` for relationships, so Obsidian's graph view works.
  - Import reads those files back. Matching uses `cortex_id`, so it's idempotent. It also reads plain vault notes:
    the kind comes from the `kind:` property or the folder name, `tags` and inline `#tags` become tags,
    and `[[wikilinks]]` become relationships.
  - If a record was renamed since the last export, re-exporting moves its file instead of duplicating it.
  - If you edit in both places, import before you export. Export overwrites the files it owns.

## Architecture

```
CortexDomain    value types: RecordKind (kinds, statuses, fields), Record, Link, Relation, QuickCapture
CortexStore     SQLite wrapper, schema migrations, RecordStore (CRUD, tags, links, FTS search, dashboard)
CortexMarkdown  Frontmatter parser/renderer, MarkdownBridge (export/import)
CortexApp       SwiftUI app (AppModel + views); depends on the three modules above
cortex          CLI over the same store
CortexSelfTest  executable test suite
```

- There is **one record table plus kinds**, not a table per module. This is what lets anything be captured
  first and associated or re-categorised later. Kind-specific data lives in a `fields` JSON column,
  defined per kind in `RecordKind.fields`.
- **Adding a kind** takes one case in `RecordKind` with its area, statuses and fields. No migration is needed.
- **Schema changes** go through `PRAGMA user_version` steps in `RecordStore.migrate()`.
- **Extensibility for APIs and agents**: `RecordStore` is the single domain API, and the `cortex` CLI exposes
  it today (`--json` output). An MCP server, Shortcuts actions or importers (e.g. TenderNed feeds) can
  be added as new targets that depend on `CortexStore` without touching the UI.

### Why SQLite instead of SwiftData
SwiftData's `@Model` macros ship with full Xcode, not the Command Line Tools. Raw SQLite also gives
FTS5 full-text search, a file that other tools (the CLI, agents, backups) can open, and explicit migrations.

## CLI

```bash
cortex capture "tender: Quay wall inspections #infrastructure !2 due:2027-01-10"
cortex search "quay kind:tender"          # add --json for machine-readable output
cortex dashboard
cortex link <from-id> <to-id> supports    # id prefixes from `list` work
cortex export ~/Obsidian/Vault/Cortex
cortex import ~/Obsidian/Vault
```

## Known limitations (MVP)
- No undo. Deletion asks for confirmation.
- If the CLI edits a record while that same record is open in the app's editor, the editor's copy wins on the next keystroke.
- There's no system-wide capture hotkey yet. Use the menu-bar icon.
- There's no app icon yet.
