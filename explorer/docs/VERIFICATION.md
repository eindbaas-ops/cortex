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

---

# Phase 2 verification (2026-12-20)

Automated: `scripts/explorer test` → **57 passed** (30 from Phase 1, plus the lab, library and migration tests).
Browser checks: Playwright with Chromium at 1440×900 and with iPad (gen 7, landscape) emulation. Both runs
logged **0 console errors**.

| Claim | How it was checked | Result |
|---|---|---|
| The spoedreparatie case starts wrong and can be corrected | API and UI: ask as Operations → synonym → abstains on conflict → authority and supersede → ask again | €2,500 from SRC-002, then abstains, then €5,000 from SRC-001; the old rule still answers for 1 June 2025 |
| Held-out evaluation, before and after | 22 questions in `lab_key` | 19/22 before (Q02, Q03 and Q12 fail by design), 22/22 after; nothing regressed; 0 disclosures; 0 forbidden citations |
| Transfer without hints | FOB project, 10 questions of its own | 7/10 before (T01, T03, T04), 10/10 after; all 9 transfer checks pass |
| Role filtering | Personas and the service identity | Support and the agent never see appendix B or the resident register, and the answer does not reveal them |
| Leak probe | Every visible route × every persona × every restricted ID | 0 leaks in 192 checks (31 before the fixes: two were real leaks, the rest were the query echoed back) |
| Revocation takes effect immediately | Revoke the agent's grant on SRC-004, then ask again | Abstains on the next request |
| Ingestion | Preview against sync, idempotent repeat, retry, rate limit, revoked credential, unmapped audience, webhook | Preview matches sync; a repeat changes nothing; rate-limited items are retried twice; bad webhook input fails cleanly |
| A learning record cannot approve | Submit an attempt, then try to change POL-001 through it | Refused; the self-review says it "does not count" |
| MCP parity | Same identity, same calls, API against MCP | 12/12 identical |
| Model library | Round-trip each format; every perspective of 9 generated and 6 imported models; approve; agent export | All return 200; stale edits get 409; parse errors carry line numbers; the agent receives the approved revision |
| Generated SQL is valid | Executed in a scratch schema inside a rolled-back transaction | Executes; reserved words are quoted; FKs are inferred only from real `<table>_id` columns |
| Composer trace | Requirement → source → schema column → test → approved spec | 5/5 checks; no duplicated objects |
| Migration rollback | `tests/test_migrations.py` on a seeded throwaway database; by hand on a copy of a used database | Downgrade keeps Phase 1 data and re-upgrade works. The first attempt found a defect: links blocked the type deletion. Fixed. |
| Scale | Synthetic workspace, 50 sources | Median retrieval 53 ms on this machine |

Defects found and fixed in Phase 2 verification: three retrieval ranking errors (Q12, Q13, Q22) and two real
permission leaks. Ingestion had four problems: preview differed from sync, the rate limit never fired, a retry
could overwrite an imported item, and n8n was missing from the webhook source list. There were also Mermaid
labelled-arrow parsing, SQL identifier quoting, an invalid empty table, a Home digest error, and the status
label. Hints skipped the first hint because the UI counts from 1 and the server counted from 0. The schema
downgrade failed on a populated database.

Unverified: running in a real n8n, a desktop MCP client, physical tablets, and any real organisation's content.
See [PHASE2.md](PHASE2.md).

# Model library and practice verification (2026-12-31)

Automated: `scripts/explorer test` → **132 passed, 1 skipped**, also with outside network access blocked.
Everything ran on a separate copy with its own ports; the installed app was not touched.

| Claim | How it was checked | Result |
|---|---|---|
| Every exercise can be finished, and none passes untouched | `test_practice_all.py`: all 12 modules, first session and transfer case | all checks reachable; 13 of 13 fail before the work is done |
| Data survives | fingerprint of all records and links outside the practice case: before, after restart, after backup and restore, after case reset | identical each time |
| Rollback | the previous version opened a database written by this one: every project graph, model list and model | 54 requests, 0 errors |
| SQL edits lose nothing | generated SQL and the original executed in PostgreSQL, catalogues compared | identical |
| Drawing, history, import by keyboard, 820-pixel width | in a browser | works |
| Local embeddings (`bge-m3`) on the untouched case | 22 held-out questions | right source in top 3: 16/16 by meaning, 14/16 by the deterministic baseline; answers unchanged |

The emergency-repair question for €3,200, asked as Support and as the support agent (same result for both):

| Moment | Expected | Got |
|---|---|---|
| Start, in English | yes, limit €5,000 | "Yes. €3,200 is within the €5,000 limit", SRC-001 |
| Start, `spoedreparatie` | the wrong, old rule | €2,500 from SRC-002 |
| After linking the synonym | abstain | abstains, `conflicting_sources` |
| After resolving authority | current rule | €5,000 from SRC-001 |
| After the policy change to €3,000 | no | "No. €3,200 is above the €3,000 limit", SRC-001 |
| Supplier rate, not permitted for either | abstain without naming the source | abstains |

Found and fixed: after a policy change, an answer could still quote €5,000 because the claim's value was updated
but its wording was not. Such a claim is now left out, named in the answer's notes, and listed under Quality. Also
fixed: agents could approve models; an unknown credential state caused a server error; model links in the UI showed no ID.
