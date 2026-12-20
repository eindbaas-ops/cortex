# FEAT-001 Develop into research

Approved specification `explorer.approved-spec/v1` · project CMP (Composer / Develop into research) · baseline v1 `5d782a8c-c660-457f-8519-ef3f03bdcd86`

- Approved by **ramon** at 2026-12-20T16:19:53Z: First complete scope for the receiving agent
- Content SHA-256 of the JSON export is recorded with the baseline; regenerate to verify.
- Feature revision 1. Target repository: eindbaas-ops/cortex; base revision: _unverified_

> This is an approved design, not authority to execute. Engineering work is requested through the AUTARCH GitHub engineering queue and follows the Paperclip lifecycle and its human gates.

## Problem and outcome

**Problem.** Turning a passage into research means copying it out of Composer and rebuilding context by hand, which loses the link to the source revision and mixes private material across workspaces.

**Affected actor.** Researcher writing in Composer

**Desired outcome.** From a selected passage, the researcher reviews a structured research proposal while the manuscript stays untouched.

**Current process.** Manual copy into a chat (PRC-001).

## In scope

- Selection action in Composer
- Authorised context retrieval for one workspace
- n8n workflow calling a versioned research skill with a configurable model
- Validation of the proposal before anyone sees it
- Author review: accept or reject

## Excluded

- Publishing anything (Convergency handoff stays separate)
- Writing citations the model cannot support
- Editing the manuscript automatically
- iPad sketch import

## Constraints

- Works with Ollama stopped and no paid credentials (degrades to a clear 'unavailable' state) (FEAT-001)
- Private workspaces never leak into another workspace's context (FEAT-001)

## Stakeholders

- STK-001 Researcher (author): Writes in Composer, reviews proposals

## STORY-001 Develop a passage into research

As a researcher, I want to select a passage in Composer and choose “Develop into research”, so that I can review a research proposal while preserving my original words.

**Main path**

1. Select a passage in a manuscript
2. Choose “Develop into research”
3. Composer sends the passage, manuscript ID and revision with a new request ID
4. Context is retrieved from this workspace only
5. The research skill drafts a proposal
6. The proposal is validated
7. The author reviews and accepts or rejects it

**Alternatives**

1. The manuscript changed while the proposal was prepared: show a stale-source warning
2. The author rejects the proposal: nothing is stored as accepted

**Failure cases**

1. The model returns malformed output: show an error, create no accepted records
2. The connection drops: retrying with the same request ID yields one proposal
3. Ollama is stopped: report that the research route is unavailable

## Requirements

### REQ-001 Preserve the selected passage and source revision (rev 1, must, functional)

The proposal stores the selected passage and the manuscript revision it came from; the manuscript is never modified by the workflow.

Derives from: STORY-001; Data: COL-003, COL-007; Implemented by: SVC-001, SVC-005; Decisions: DEC-002

- **AC-001** (rev 1) Given a selection made at revision 7, when a proposal returns after revision 8 exists, then the manuscript stays unchanged and the reviewer sees a stale-source warning Tests: TEST-001.

### REQ-002 Restrict context to authorised sources (rev 1, must, functional)

Context retrieval only includes records from the workspace that made the request.

Derives from: STORY-001; Implemented by: SVC-002

- **AC-002** (rev 1) Given two isolated workspaces, when a request is made from one of them, then the request contains zero records, titles or excerpts from the other Tests: TEST-002.

### REQ-003 Validate the proposed research output (rev 1, must, functional)

Model output is validated against the proposal schema before it is shown or stored.

Derives from: STORY-001; Depends on: REQ-005; Implemented by: SVC-004

- **AC-003** (rev 1) Given the model returns a malformed response, when the workflow validates it, then a visible error appears and no accepted records are created Tests: TEST-003.

### REQ-004 Require author review (rev 1, must, functional)

A proposal stays pending until its author reviews it; rejection discards it without side effects.

Derives from: STORY-001; Data: COL-005; Implemented by: SVC-005

- **AC-004** (rev 1) Given a validated proposal, when the author has not reviewed it, or rejects it, then it remains pending, or the original is preserved and nothing is published Tests: TEST-004.

### REQ-005 Recover from a lost connection (rev 1, must, functional)

Requests are idempotent by request ID so retries never duplicate proposals.

Derives from: STORY-001; Data: COL-002; Implemented by: SVC-003

- **AC-005** (rev 1) Given a job that timed out, when the same job is retried, then there is one logical proposal with the same request ID Tests: TEST-005.

## Decisions

- **DEC-001** Where does the research skill run first? [open]
- **DEC-002** Store proposals apart from manuscripts [resolved]: A separate research_proposals table keyed by request ID; the manuscript is never written.

## RQ-001 Which costs still decide make-or-buy when expertise is cheap? (illustrative)

> [Illustrative passage] When a firm can ask a capable model for expert advice at almost no cost, the old reason to hire a consultancy weakens. Yet firms still buy. Perhaps what they buy was never only expertise: it was accountability, coordination and someone to absorb blame.

When access to expertise becomes inexpensive, which costs still determine whether a firm makes or buys a service?

**Assumptions**

- Model-provided expertise is cheap enough to change the cost of advice
- Firms can judge the quality of advice they receive

**Competing explanations**

- Transaction costs of coordination and monitoring remain decisive
- Firms buy accountability and liability transfer, not knowledge
- Integration and change management costs dominate the purchase

**Evidence gaps**

- No data yet on consultancy spend after model adoption
- No measure of how firms price accountability

**Outline**

- Question and scope
- Transaction-cost baseline
- What cheap expertise changes
- Costs that remain
- Evidence needed

**Citations:** _none. Unsupported citations are left empty._

## Interfaces and components

- **SVC-001** Composer selection action (service, proposed). Captures the passage, range, manuscript ID and revision; issues a request ID. implements REQ-001; passes to SVC-002.
- **SVC-002** Authorised context retrieval (service, proposed). Fetches context for the requesting workspace only. implements REQ-002; passes to SVC-003.
- **SVC-003** n8n research workflow (service, proposed). Orchestrates retrieval, skill call and validation; idempotent by request ID. implements REQ-005; reads COL-003; writes TBL-001; passes to SKL-001.
- **SVC-004** Proposal validator (service, proposed). Validates model output against research_proposal/v1; rejects malformed output. implements REQ-003; passes to SVC-005.
- **SVC-005** Author review queue (service, proposed). Shows pending proposals with stale-source warnings; accept or reject. implements REQ-001, REQ-004; reads COL-003; writes COL-005.
- **SKL-001** Research proposal skill (skill, proposed). passage, context excerpts, workspace ID implements FEAT-001; passes to MDL-001.
- **MDL-001** Configurable research model (model, proposed). Per-task routing; benchmark before choosing a size passes to SVC-004.

## Data definitions

| ID | Logical ID | Type | Nullable | State | Needed by |
|---|---|---|---|---|---|
| TBL-001 | `pg:composer_sandbox/composer.research_proposals` | table |  | proposed |  |
| COL-001 | `pg:composer_sandbox/composer.research_proposals.id` | uuid | no | proposed |  |
| COL-002 | `pg:composer_sandbox/composer.research_proposals.request_id` | text | no | proposed | REQ-005 |
| COL-003 | `pg:composer_sandbox/composer.research_proposals.source_revision` | integer | no | proposed | REQ-001 |
| COL-004 | `pg:composer_sandbox/composer.research_proposals.manuscript_id` | uuid | no | proposed |  |
| COL-005 | `pg:composer_sandbox/composer.research_proposals.status` | text | no | proposed | REQ-004 |
| COL-006 | `pg:composer_sandbox/composer.research_proposals.payload` | jsonb | yes | proposed |  |
| COL-007 | `pg:composer_sandbox/composer.research_proposals.passage` | text | no | proposed | REQ-001 |

## Expected tests

| Requirement | Criterion | Test |
|---|---|---|
| REQ-001 | AC-001 | TEST-001 |
| REQ-002 | AC-002 | TEST-002 |
| REQ-003 | AC-003 | TEST-003 |
| REQ-004 | AC-004 | TEST-004 |
| REQ-005 | AC-005 | TEST-005 |

## Unresolved questions

- DEC-001: Run the research skill on a local Qwen model first, or allow cloud escalation from day one?
- FEAT-001: Who reviews proposals when the author is away?
- REQ-002: Does 'authorised' include CORTEX records shared into the workspace, or only Composer's own?
