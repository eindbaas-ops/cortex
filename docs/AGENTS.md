# CORTEX agent integration contract

The `cortex` command line tool is the integration surface for external agents (Claude Code, n8n, scripts).
It works on the same SQLite database as the app. Every command accepts `--json` and then prints JSON on
stdout. On failure it prints `{"error": "…"}` and exits with status 1.

## Rules

1. **Set `CORTEX_AGENT=<name>`** (or pass `--agent <name>`) whenever an agent runs the CLI. Then the
   commands that change the database directly are refused: `capture`, `link`, `restore`, `import`,
   `import-bibtex` and `fixtures`. An agent can only read and **propose**.
2. **Proposals change nothing** until a person accepts them in the app (Review ▸ Agent Proposals).
   Records that come from an accepted proposal get `origin: "agent:<name>"` and `verified: false`.
   They are marked as AI-suggested in the interface until a person confirms them.
3. **Agents cannot publish.** Approval and publication exist only in the app, behind an explicit
   human confirmation of the exact payload. `cortex publication …` is read-only.
4. **Agents cannot delete.** There is no delete command. Deleted records can be restored, and every
   content change is kept in revision history.
5. **Do not invent sources.** A citation `[@key]` resolves only to a source record in the library.
   Unknown keys are reported, never filled in. To suggest a source, propose a `source` record with the
   metadata you actually have. A person then verifies it against the original.

`CORTEX_DB=/path/to/file.sqlite` points the CLI at another database, such as a disposable copy for
experiments. Ids can be shortened to any unique prefix.

## Reading

| Command | Returns |
|---|---|
| `search <query> [--kind k] [--limit n]` | `[Record]`. Full-text search over titles, bodies, fields, tags and PDF text; supports `#tag` and `kind:theory`. |
| `list [kind] [--unverified]` | `[Record]` |
| `get <id>` | `{record, connections:[{relation, label, direction, link_id, locator, note, other:Ref}], evidence, attachments, revisions, publication}` |
| `dossier <id>` / `summary <id>` | `{dossier:Ref, question, groups:{<kind>:[Ref]}, hypotheses:[{hypothesis:Ref, balance, evidence}], open_questions, unverified}` |
| `evidence <id>` | `{claim:Ref, balance:{supporting,contradicting,weightFor,weightAgainst,unverified}, evidence:[{evidence:Ref, relation, strength, locator, note, origin}]}` |
| `duplicates [--threshold 0.6] [--kind k]` | `[{a:Ref, b:Ref, score, reason}]`. Same DOI, ISBN or citation key, or similar titles. |
| `history <id>` | `[{id, version, reason, label, author, wordCount, createdAt}]` |
| `render <manuscript-id> [--markdown f] [--html f]` | Manuscript with citations resolved and a reference list built from stored metadata. |
| `publication issues <id>` | What blocks approval: missing title, slug or abstract, unresolved citations, unverified sources, missing figures. |
| `kinds`, `relations` | The vocabularies below. |

`Record` fields: `id, kind, title, body, status, priority, dueDate?, fields{}, tags[], pinned, version,
epistemic?, origin, verified, createdAt, updatedAt`. `Ref` is `{id, kind, title, status, verified, origin}`.

## Proposing

```bash
export CORTEX_AGENT=research-assistant
cortex propose note --kind finding --title "Firms insource analytics after LLM adoption" \
  --body "Summary of …" --epistemic evidence --link <hypothesis-id>:supports \
  --rationale "From the report the user shared on 2026-12-10" --json
cortex propose evidence <source-or-annotation-id> <hypothesis-id> --relation contradicts \
  --strength moderate --locator "p. 14" --note "Small sample; consultancy-reported data"
cortex propose link <from-id> <to-id> --relation appliesTo
cortex propose update <id> --field doi=10.1234/abc --tag needs-check
cortex propose revision <manuscript-id> --body-file revised.md --rationale "Tightened section 2"
cortex propose manuscript --title "Make, buy or prompt" --body-file draft.md \
  --field abstract="…" --link <dossier-id>:partOf --rationale "Draft from the dossier's findings"
cortex propose --json-file proposal.json     # or - for stdin
```

Each prints `{"proposal_id": "…", "status": "pending"}`. `cortex proposals --status all --json` lists
them with their outcome. A JSON proposal looks like this:

```json
{
  "action": "create_record",
  "rationale": "why this is worth recording",
  "target_id": null,
  "payload": {
    "kind": "finding", "title": "…", "body": "…", "epistemic": "evidence",
    "fields": {"locator": "p. 3"}, "tags": ["ai"],
    "links": [{"to": "<record-id>", "relation": "supports"}]
  }
}
```

| action | target_id | payload |
|---|---|---|
| `create_record` | — | `kind` (not `manuscript`: use `create_manuscript`), `title`, optional `body`, `fields`, `tags`, `epistemic`, `links` |
| `update_record` | record | any of `title`, `body`, `fields` (merged), `tags` (added) |
| `link` | — | `from`, `to`, `relation` |
| `add_evidence` | — | `from` (evidence), `to` (claim), `relation` (`supports` or `contradicts`), optional `strength`, `locator`, `note` |
| `revise_manuscript` | manuscript | `body`, optional `title`. Accepting keeps the old text in history. An approved manuscript goes back to Review. |
| `create_manuscript` | — | `title`, optional `body`, `fields` (e.g. `subtitle`, `abstract`, `slug`), `tags`, `links` (default relation `partOf`). Accepting creates the manuscript as a **Draft** in Publications, marked as agent-written; it never starts in Review or later. Sending it to Review, approval and publishing stay with a person. |

## Requests from the person

A person can ask for help from the app (⌘J, **Ask an Agent**) or from Composer (Links & agents, or a
research dialogue). Each request records the context they were in.

| Command | Returns |
|---|---|
| `requests [--status open\|answered\|closed\|all]` | Requests waiting for an agent |
| `request <id>` | The instruction, workspace, view, dossier and selected records |
| `propose … --request <id>` | A proposal that answers the request; it is shown beside the affected records |
| `proposals --request <id>` | What has been proposed for a request so far |

If the person has set an agent command (app: Ask an Agent ▸ Agent command; database setting
`agent.command`), CORTEX starts it for each request with `CORTEX_REQUEST=<id>`, `CORTEX_AGENT` and
`CORTEX_DB` set. The command answers with `cortex propose … --request "$CORTEX_REQUEST"`. In a research
dialogue, answer with `propose update <record-id> --body …`: the record's current text followed by a
paragraph starting `**Agent (your name):** `. The person accepts it into the conversation or rejects it.

Agents never use the web Composer's API (docs/API.md): it is for people signed in from a browser.

## Vocabularies

**Epistemic status** (`epistemic`): `establishedTheory`, `sourceMaterial`, `interpretation`, `hypothesis`,
`evidence`, `counterevidence`, `conclusion`, `unresolved`.

**Evidence strength**: `strong`, `moderate`, `weak`, `anecdotal`.

**Relations**: `supports`, `contradicts`, `cites`, `tests`, `derivesFrom`, `appliesTo`, `answers`,
`authoredBy`, `annotates`, `partOf`, `informs`, `involves`, `related`, plus the legacy `validates` and
`blocks`. Run `cortex relations` for their labels in both directions.

**Kinds**: run `cortex kinds`. The research kinds are `dossier`, `question`, `researchHypothesis`,
`framework`, `methodology`, `finding`, `counterargument`, `caseStudy`, `source`, `annotation`, `author`,
`theory`, `concept`, `organisation`, `industry`, `process`, `market`, `regulation`, `technology`,
`claim`, `manuscript`, `course`, `studyUnit`, `certification`, `competency`, `note`, `idea`, `quotation`
and `weblink`.

## Publication payload (CORTEX → n8n)

Only the app sends it, after a person has approved the manuscript and confirmed the SHA-256 of the
exact bytes shown in the preview. `POST <webhook>` carries these headers:

```
Content-Type: application/json
Authorization: Bearer <token from the macOS Keychain>     (header name and scheme configurable)
Idempotency-Key: cortex:<article-id>:r<revision>:<content-hash>
X-Cortex-Schema: cortex.publication/v1
X-Cortex-Payload-SHA256: <sha256 of the body>
```

The body has snake_case keys and ISO 8601 dates:

```json
{
  "schema": "cortex.publication/v1", "generator": "CORTEX 2.0",
  "article_id": "…stable across revisions…", "revision": 1, "idempotency_key": "cortex:…:r1:…",
  "title": "…", "subtitle": "…", "slug": "make-buy-or-prompt", "abstract": "…", "byline": "…",
  "collection": "…", "keywords": ["…"], "language": "en",
  "approved_at": "2026-12-17T10:00:00Z", "first_published_at": "…(revision 2 and later only)…", "word_count": 2400,
  "content_markdown": "…citations resolved, References appended…",
  "content_html": "<article>…</article>",
  "bibliography": [{"citekey": "…", "formatted": "…", "formatted_html": "…", "authors": ["…"], "year": "…",
                    "title": "…", "container": "…", "doi": "…", "url": "…"}],
  "media": [{"filename": "chain.png", "mime": "image/png", "bytes": 1234, "sha256": "…",
             "path": "media/chain.png", "data_base64": "…"}]
}
```

The payload never contains private notes, other records, hypotheses, annotations, source PDFs,
`%% private %%` comments, `[[record links]]` (only their visible label remains), unapproved edits or
credentials. On success the webhook should answer 2xx, optionally with `{"url": "<public url>"}`.
CORTEX retries network errors, 429 and 5xx with the same idempotency key. A key that succeeded once is
never sent again. Other 4xx responses fail immediately and are recorded in the publication history.

`scripts/mock-n8n.py` is a local stand-in that implements this contract.
