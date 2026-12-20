# Verification report (2026-12-20)

Environment: Linux cloud container, PostgreSQL 16, Python 3.13, Node 22, Chromium via Playwright.
All runs against a fresh cluster (`scripts/explorer reset && setup && start`). Nothing ran on the Mac.

## Automated tests

`scripts/explorer test` → **30 passed** (`backend/tests`, separate `explorer_test` database).

| Area | Tests |
|---|---|
| Core (13) | seed shape; denied cross-workspace read and search; cross-workspace link refused; link validation (not permitted, duplicate, self, dangling); dependency cycle shown; attribute schema validation; edit conflict 409; revisions append-only (trigger); moving a node leaves meaning unchanged; viewer cannot write; impact from a column; search by logical column name; Composer selection idempotent |
| Spec flow (10) | readiness blocks requirement without criterion; approval refuses a stale review; approve v1 and export (schema-valid, reproduced, SHA matches); unchanged spec cannot be re-approved; baseline immutable; evidence import idempotent and attributed; unknown/mismatched IDs reject the whole import; edit after approval → draft diff + stale evidence, v1 unchanged; v2 supersedes v1; GitHub preview shows missing fields and parses with the real `autarch-engineering/tools/intake_sync.py` |
| Catalogue (7) | seeded snapshots; compare flags removed column, rename candidate and type change; re-inspection is change-free; catalogue role cannot write or read rows; raw credentials refused; SQLite adapter on a disposable file; import snapshot and intended model |

## Demo checklist, driven in a real browser (Playwright, Chromium)

| Spec item | Result |
|---|---|
| Create project, story, requirement, criterion; reopen after restart | **Passed.** Created via UI, stack stopped and restarted, Home → Resume reopened the project with AC-001 selected, edited text intact, history rev 2 / rev 1. |
| Requirement ⇄ column navigation, grid and canvas | **Passed.** From `source_revision` the ER view highlights it and lists REQ-001; opening REQ-001 selects it in the grid and on the map. |
| Approve v1, export, validate, reproduce | **Passed.** UI shows *Valid* and *Reproduced*. Downloaded JSON validates against `approved-spec.v1.schema.json`; its SHA-256 `567385db…447bea` equals the stored `content_sha256` (`examples/FEAT-001-baseline-v1.json`). |
| Modify, diff, v1 intact | **Passed.** Diff shows 1 changed requirement; v1 export byte-identical after the edit. |
| Evidence twice → one | **Passed.** Import 1: created 5. Import 2: unchanged 5. Coverage: REQ-001 *stale* after edit, REQ-002 *simulated pass*. |
| Compare snapshots → affected requirements | **Passed.** Synthetic snapshot shows removed `source_revision`, rename candidate `source_rev`, retyped `request_id`, added `reviewed_at`; REQ-001 opens from the diff. |
| Denied cross-workspace | **Passed.** Isolated project and object URLs show *Access denied*; search for its content returns 0; `auditor` sees only the isolated workspace. |
| Stale edits | **Passed.** Second tab save → conflict banner; *Apply mine on top* saves rev N+1. |
| Works with integrations disabled | **Passed.** All integrations off; no outbound connection is made by the app. |
| GitHub preview | **Passed.** Missing *frequency* and *savings* shown; no issue created (`created_external_issue: false`). |
| iPad portrait / landscape | Checked by screenshot (1024×1366 and 1366×1024 emulation). Inspector becomes an overlay. Not tested on a physical iPad. |

No console errors in any browser run after the fixes listed below.

## Defects found and fixed during verification

Start script held the pipe open; old API survived a reset; *Add* on an empty map did nothing; inline grid
edits lost focus; a 409 conflict returned 500; stale title shown after *Apply mine*; inspector overflowed on
long code; "Given Given" in seeded criteria; catalogue role could not read `alembic_version`; impact too
broad through `part_of` features and `flows_to`; default map fit too small; iPad inspector and nav numbers.

## Simulated or illustrative (labelled in the UI and data)

- The second Composer schema snapshot is **synthetic** (badge *synthetic*).
- `evidence-example.simulated.json` results are **simulated** (`simulated: true`, shown as *simulated pass*).
- The Composer research question `RQ-001` and some criteria are **illustrative**.
- The schema change proposal's SQL is **illustrative and never executed**.
- The Composer selection adapter is tested with **fixtures**; no live Composer.

## Unverified assumptions

- Composer's real selection payload and storage (its code is not on GitHub). `composer.selection/v1` is a proposal.
- `composer.research_proposals` columns are a design proposal, not observed from a real Composer database.
- macOS path (`brew install postgresql@16`, `pg_ctl` on PATH) is written but **not run on a Mac**.
- Performance beyond the seeded size (≈40 objects) is untested; traversal bounds are the only guard.

## Remaining limitations

1. **No real authentication.** The actor is a header; workspace permissions are enforced on the server,
   but whoever can reach `127.0.0.1:8765` can pick any local user.
2. Not built yet from the spec: custodian/agent suggestions, model settings, iPad import, real-time
   multi-user presence, attachments, saved-view sharing, full-text search ranking.
3. Impact does not follow `flows_to` (listed under *unknowns* in every answer).
4. Map layout is simple (*Tidy unplaced* grid); no automatic layered layout.
5. Undo is per browser session only.
6. One migration; no downgrade beyond `alembic downgrade base`.
7. Catalogue adapters: PostgreSQL and SQLite only; MySQL/others not implemented.

## Next three improvements

1. Real local authentication (OS keychain-backed passkey or a pairing code like Composer's), keeping the
   same `require_workspace` checks.
2. Reconcile the Composer adapter with the actual Composer code once it is committed, and replace the
   synthetic snapshot with a real inspection of Composer's database.
3. Custodian proposals: agents propose objects and links as `proposed` with sources, a person accepts them,
   reusing the existing revision and approval model.

## Files

All new, under `explorer/` (nothing outside it changed):
`scripts/explorer`, `.gitignore`, `README.md`, `docs/{ARCHITECTURE,COMPATIBILITY,VERIFICATION,EXTENSIONS}.md`,
`schemas/{approved-spec,evidence}.v1.schema.json`, `examples/*`,
`backend/{requirements.txt,alembic.ini}`, `backend/migrations/**`, `backend/ontology_explorer/*.py` (12 modules),
`backend/tests/*.py`, `frontend/{package.json,package-lock.json,tsconfig.json,vite.config.ts,index.html}`, `frontend/src/*`.
