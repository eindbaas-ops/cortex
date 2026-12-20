# Compatibility note (2026-12-20)

What the Explorer build found, and how it relates to the systems around it. Each line is marked:
**observed** (read in code or a running system), **documented** (stated in docs, not verified),
**proposed** (an interface Explorer defines), **unavailable** (could not be inspected).

## Sources inspected

| Source | State | Finding |
|---|---|---|
| `eindbaas-ops/cortex` `main`/branch at `41d92fa` | observed | Swift Package: CortexDomain, CortexStore (SQLite+FTS5, `PRAGMA user_version` migrations, v2), CortexCanvas, CortexApp, `cortex` CLI, CortexSelfTest. No AGENTS.md/CLAUDE.md at repo root; `docs/AGENTS.md` is the CLI agent contract. No existing Explorer implementation. |
| CORTEX record model | observed (code) / documented | One record table plus kinds; kind fields in a JSON column; typed relations (`supports`, `derivesFrom`, `appliesTo`, …); revisions; optimistic concurrency by version; agents propose only. |
| Composer (web/composer, CortexServer on port 4310) | **unavailable** | Per project notes it exists only as uncommitted work on Ramon's Mac (~4k lines). Not on GitHub, not inspected. |
| `eindbaas-ops/autarch-engineering` `f30597c` | observed | `PHASE1.md`, `PHASE1-VERIFICATION.md`, `WORKERS.md/json`, `.github/ISSUE_TEMPLATE/engineering-request.md` (13 required sections + evidence section, labels `autarch:intake`, `stage:submitted`), `tools/intake_sync.py` one-shot importer. All 13 agents paused; no dispatcher. |
| Paperclip, n8n, Ollama, ORION, Convergency, Notion CORTEX, Todoist | **unavailable** here | Not contacted. Modelled only as references or disabled integrations. |

## Boundaries Explorer respects

- **Composer** owns writing. Explorer receives a selection as a *draft* research question through
  `composer.selection/v1` (**proposed**, `POST /api/projects/{id}/composer/selection`), storing manuscript ID,
  range and revision as a source reference. Tested with fixtures; no live Composer call.
- **Native CORTEX** is not read or written. Its IDs can be recorded as `source_ref(system='cortex', …)`.
  Changes to CORTEX go through its own proposal mechanism (`cortex propose …`); Explorer does not call it.
  The SQLite catalogue adapter was tested on a disposable *CORTEX-like* fixture, never on `cortex.sqlite`.
- **GitHub / AUTARCH**: Explorer only *previews* an engineering request. Headings are byte-identical to the
  template (verified by a test that runs the real `intake_sync.parse_request` on the preview). Missing
  frequency and savings are shown as missing; the importer rejects the preview until a person fills them.
  No issue is created, no label applied, no agent dispatched. Approval ≠ authority to execute.
- **Paperclip** lifecycle is untouched and only mentioned by reference.
- **Convergency / publication**: nothing in Explorer publishes.

## Discrepancies with the proposed split (spec §3)

1. Composer's code is not in the repository, so its real selection payload, API and storage are unknown.
   Explorer's adapter contract is a proposal to be reconciled when that work is committed.
2. The spec suggests the Explorer could live beside the CORTEX app. It lives in `cortex/explorer/` as an
   isolated directory (no shared code, database or build) so the Swift app is unaffected, and no second
   remote repository or queue was created. Moving it to its own repository later is a directory move.
3. CORTEX uses one record table with kind JSON; Explorer uses typed tables for identity, lifecycle and
   permissions with JSONB attributes. This follows spec §5 and is reversible through source references.
4. `research_proposals` is **proposed** and lives only in a disposable `composer_sandbox` database.
