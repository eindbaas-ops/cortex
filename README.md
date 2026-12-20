# CORTEX 2.0: Research, Thesis & Publication Studio

A native, local-first macOS workspace for serious interdisciplinary research. It keeps your sources,
theories, hypotheses and evidence connected, and it treats long-form writing as the centre of the work.
It takes you from a theory met in a course to a published article without leaving the app.

CORTEX is the private source of truth. Publication goes out deliberately: `CORTEX → n8n → public journal`,
approved articles only.

## Run it

Requires macOS 14+ and the Swift toolchain (Command Line Tools are enough; Xcode is not needed).

```bash
scripts/bundle.sh            # builds build/Cortex.app
scripts/bundle.sh --install  # also copies it to ~/Applications and links `cortex` into ~/.local/bin
swift run CortexSelfTest     # the test suite (exit code 1 on failure)
```

Data lives in `~/Library/Application Support/Cortex/`: `cortex.sqlite`, `Attachments/`,
`Backups/` and `Outbox/`. Set `CORTEX_DB=/path/to/file.sqlite` to work on another database, for
example a disposable copy.

Choose **Open Example Dossier** on the empty desk to load the illustrative "The Firm" dossier
(tagged `#fixture`, removable in one step). Its sources are placeholders marked **unverified**.
Check each against the original before you cite it.

## The workspace

| Area | What it holds |
|---|---|
| **Research Desk** | Dossiers with their central question, manuscripts in progress, what you are studying, and what waits to be processed. |
| **Inbox** | Rapid capture (⌘K, or the menu-bar icon): ideas, quotations, links, excerpts. Classify later. |
| **Research** | Dossiers, research questions, hypotheses, theoretical frameworks, methodologies, findings, counterarguments, case studies. |
| **Library** | Sources on shelves: papers and chapters, books, legislation and case law, government publications, company reports, websites, lecture and course material, correspondence and interviews. Bibliographic metadata, citation keys, PDF attachments with searchable text, a PDF reader that turns selected passages into annotations with page numbers, and provenance. |
| **Knowledge Atlas** | Authors, theories, concepts, organisations, industries, processes, markets, regulations, technologies and claims. All are connected by typed relations with backlinks on every record. |
| **Writing** | The Writing Studio and Publications. |
| **Education** | Courses, study units, certifications and competencies. From a study unit, **New Theory from This Unit…** records a theory and connects it to a dossier and a hypothesis in one step. |
| **Review** | Agent proposals, unverified records, unconnected records, recently deleted records. |
| **Strategy & Ventures** | The 1.0 objectives, opportunities, tenders, ventures and experiments, kept intact in a secondary workspace. |

### Research integrity

- Every record can carry an **epistemic status**: established theory, source material, personal
  interpretation, hypothesis, empirical evidence, counterevidence, conclusion or unresolved question.
- **Evidence** is a typed link from a source, annotation, finding or case to a hypothesis or claim. It
  either supports or contradicts, and records its strength, the exact page or location, and the
  limitations noted. Hypotheses show the balance of evidence for and against.
- **Verification** is explicit. Records from imports and agents arrive unverified. A manuscript that cites
  an unverified source cannot be approved.
- **CORTEX never invents citations.** `[@key]` resolves only to a source in your library, and the
  bibliography is built only from stored metadata. Unknown keys are reported, never filled in.
- **AI-generated material is marked.** Agents can only propose changes. Accepted proposals carry
  `origin: agent:<name>` and stay unverified until you confirm them.

### Writing Studio

A serif writing column at a comfortable measure, with an outline and a side pane. Shortcuts:

- ⌃⌘F: distraction-free focus mode
- ⌥⌘1 to ⌥⌘5: side panes for **Details** (abstract, slug, collection, target words), **Preview**
  (typeset exactly as exported), **Sources** (read a source and its annotations beside your text, cite or
  quote with one click), **References** (generated bibliography, unresolved keys, unverified sources) and
  **History** (versions, line-by-line comparison, restore)
- ⇧⌘C: insert a citation
- ⌘S: save a named version

The editor supports Markdown with Pandoc citations (`[@coase1937nature, p. 390]`), tables, figures
(`![Caption](attachment:<id>)`, images attached to the manuscript), `[[record links]]` and
`%% private notes %%` that never leave CORTEX. Export goes to Markdown or to publication-ready HTML.

### Composer (web)

A writing and capture surface that runs in the browser, on a laptop or a phone on the same machine's
network setup, and installs as an app (PWA). It is served by CORTEX itself on `http://127.0.0.1:4310`
and uses the same database: there is no second store.

- **Open it** with ⌃⌥N from anywhere (quick capture), File ▸ Open Web Composer (⇧⌘O), Capture
  (⇧⌘N), or "Open in Web Composer" on any record. Each opens with a one-time pairing link.
- **Modes**: Capture (quick-capture syntax), Source (bibliographic fields, quotations; saved
  unverified), Dialogue (ask a research agent; answers arrive as proposals you accept), Concept and
  Long-form (outline, preview with citations and bibliography, checkpoints, history and restore).
- **Beside the text**: related records, citation search (only sources stored in CORTEX), connections and
  proposals, and a canvas of the record's neighbourhood.
- **Never loses text**: every keystroke goes to an offline draft in the browser first and is saved to
  CORTEX about a second later. Saves carry the record's version, so an edit made elsewhere shows
  *Use theirs* / *Keep mine* instead of being overwritten.
- **Browser extension** (`extensions/cortex-capture`, load it unpacked in Chrome, Edge or Brave): the
  toolbar button or right-click menu sends the page, a link or a selection to Composer as a source.
- **Convergency** adds a private `editorial_url` to its authenticated article status when
  `CORTEX_COMPOSER_URL` is set, so an article opens straight at its manuscript.

The API and its security rules are in [docs/API.md](docs/API.md). The native Writing Studio stays until
Composer has matched it.

### Publications

Draft → Review → Approved → Published → Revised.

- **Approve** pins the current text as a revision. Editing approved text sends it back to Review, and
  editing published text starts a Revised cycle.
- **Preview & Publish** shows the exact payload three ways: as readers will see it, as raw JSON, and as
  a list of what is excluded. It requires you to confirm that payload's SHA-256.
- The payload is versioned (`cortex.publication/v1`). It carries a stable article id, a revision
  number, an idempotency key, metadata, the approved content, a public bibliography and only the figures
  the text uses. It never carries notes, other records, hypotheses, source attachments or credentials.
- **Dry run** (the default) writes the payload to `Outbox/`. **Live** posts it to your n8n webhook with
  the credential from the macOS Keychain, over HTTPS only (plain HTTP is allowed only for localhost).
  Network errors, 429 and 5xx are retried with backoff, and an article is never delivered twice.
- **Delivered means stored by Convergency.** n8n's reply only marks a delivery as *awaiting
  confirmation*. CORTEX then asks Convergency's read-only status route (with its own token) whether that
  exact revision and payload hash were persisted, and records a receipt. "Check with Convergency" on the
  manuscript, `cortex convergency reconcile`, and the Publishing Settings button do this on demand.
- **Public articles** can be imported as publication records (`cortex convergency import`), matched by
  article id so nothing is duplicated; demonstration content stays marked as such.
- To try the whole flow locally: `python3 scripts/mock-n8n.py --token test-token`, then set
  `http://localhost:5678/webhook/cortex` as the webhook URL in Publishing Settings. With
  `--forward <convergency-ingest-url>` the stand-in relays to Convergency like the real workflow in
  `docs/n8n/cortex-to-convergency.json`.

### Safety nets

- **Edits from several places can't overwrite each other.** Records carry a version number. If the CLI
  or an agent changes a record you are editing, the app shows a banner with **Use Theirs** and
  **Keep Mine**. Nothing is silently lost, and the overwritten text stays in history.
- **Revision history** keeps autosaved snapshots (at most every 5 minutes while typing), named
  versions, approvals and every state before a restore.
- **Deleted records**, including their connections, can be restored from Review ▸ Recently Deleted.
- **Schema migrations** back up the database to `Backups/` before changing it.

## Bringing in your own material

File ▸ Import, or `cortex import`:

- **Markdown / Obsidian folders.** Kind comes from a `kind:` property or the folder name (e.g. `Theories/`).
- **Notion exports** (Markdown & CSV). Properties such as Type, Tags, Status, Authors and Year are mapped.
  Links between pages become connections, and sub-pages become parts of their parent.
- **BibTeX** (from Zotero or similar). Each entry becomes a source with its citation key. Entries stay
  unverified unless you tick "I have checked these entries" (`--checked` on the CLI).

Each import can attach everything to a dossier or course, add tags, and **Preview** first (`--dry-run`).
Importing again updates records instead of duplicating them.

**Keep private material out of this repository.** `.gitignore` excludes `private/`, `imports/`,
`vault/`, `*.bib`, `*.pdf` and databases. Your research lives in the database under
`~/Library/Application Support/Cortex`, not in the source tree.

### Grid, gallery and board views

Every record workspace can switch to a **Grid** (⌃⌘3): editable cells, choose and order fields,
filter, sort and group, linked-record pickers, and saved views. **Gallery** and **Board** (drag a card
to change its status) use the same views. **Bulk edit** shows exactly what will change before applying
it in one step, and every change lands in the records' history.

## Agents

The `cortex` CLI is the integration surface for agents: search, retrieve dossiers and sources,
summarise, find duplicates, and propose notes, evidence, links and manuscript revisions. All of it
returns JSON, and agents only ever propose. See [docs/AGENTS.md](docs/AGENTS.md) for the contract.

**Ask an Agent** (⌘J in the app, or Composer's Links & agents tab) records a request with what you are
looking at: the workspace, dossier and selected records. If you set an agent command, CORTEX starts it;
otherwise an agent picks requests up with `cortex requests`. Its proposals appear next to the records
they affect, with the agent's reasoning, for you to accept or reject.

```bash
cortex search "transaction costs kind:theory" --json
cortex summary <dossier-id> --json
CORTEX_AGENT=assistant cortex propose evidence <source-id> <hypothesis-id> --relation supports --strength moderate --locator "p. 12"
```

## Architecture

```
CortexDomain    Records, kinds, relations, epistemic model, proposals, revisions (no dependencies)
CortexStore     SQLite + FTS5: migrations, optimistic concurrency, history, attachments,
                proposals, evidence and dossier queries, publication state, fixtures
CortexMarkdown  Obsidian export/import, Notion importer, BibTeX importer
CortexWriting   Citations, bibliography, safe Markdown→HTML, manuscript renderer, outline, diff
CortexPublish   Publication service (checks, approval), versioned payload, n8n publisher, Keychain,
                Convergency status client and reconciliation
CortexCanvas    Knowledge Atlas layout and exploration
CortexServer    Private HTTP API for the web Composer (loopback, pairing, sessions)
CortexApp       SwiftUI app (also hosts the API)
web/composer    The web Composer (plain HTML, CSS and JavaScript; installable)
cortex          CLI for people, scripts and agents
CortexSelfTest  Executable test suite
```

- There is **one record table plus kinds**. This is what lets anything be captured first and associated
  later. Kind-specific data lives in a `fields` JSON column, defined per kind in `RecordKind.fields`.
  Adding a kind needs no migration.
- **Schema changes** go through `PRAGMA user_version` steps in `Migrations.swift` (currently v3), with a
  backup taken first.
- **SQLite rather than SwiftData.** SwiftData's macros need full Xcode, whereas raw SQLite gives FTS5,
  explicit migrations and a file the CLI and agents can open too.

The longer-term target, with private Azure services behind an authenticated API and an n8n route to a
public research journal, is drawn in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), together with what
exists today.

## Known limitations

- Citation formatting is a single APA-like author-date style.
- The Notion importer reads the Markdown export, not the Notion API.
- Live publishing has been tested against the local mock, not yet a real n8n instance.
- There's no app icon.
- The web Composer runs on this Mac (127.0.0.1). Using it from a phone needs the hosted API in
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), which does not exist yet.
- The browser extension is loaded unpacked; it is not in a store.
