# CORTEX private API (v1)

The API serves the web Composer and any other private client. It reads and writes the same SQLite
database as the app and the `cortex` CLI, through the same store: version checks, revision history and
proposals behave exactly as they do there.

It is **not** a publishing API. There is no route to approve, publish or delete anything, and the only
workflow step it can take is sending a Draft manuscript to Review (the same manual step as the app's
**Send to Review** button). Approval, publishing and every other status change stay in the CORTEX app,
behind a person.

## Running it

- **The CORTEX app** serves it on `http://127.0.0.1:4310` while it runs. The port is the setting
  `composer.port`; setting `composer.enabled` to `0` turns it off.
- **`cortex serve [--port N] [--allow-host name:port]`** runs it without the app, for example on a
  machine without a screen. It prints a pairing link.
- If something is already listening on the port, the app leaves it alone: Composer works through
  whichever CORTEX process is serving.

## Security model

| Concern | Rule |
|---|---|
| Network | Listens on 127.0.0.1 only. |
| DNS rebinding | Requests are refused (421) unless `Host` is `127.0.0.1:port`, `localhost:port`, `[::1]:port` or a host given with `--allow-host`. |
| Cross-site requests | A write (`POST`, `PUT`) with an `Origin` other than the server's own is refused (403). |
| Sign-in | Pairing: CORTEX makes a one-time code (valid 5 minutes, single use) and opens `…/composer/#pair=<code>`. The fragment never reaches a server log. The browser exchanges it for a session token. |
| Tokens | `Authorization: Bearer ctx_…`. Only SHA-256 hashes are stored (setting `api.sessions`). `cortex composer sessions` lists them; `cortex composer revoke <id>\|all` signs browsers out. |
| Responses | JSON with `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`. HTML gets a strict Content-Security-Policy (`default-src 'self'`, no inline script, no framing). |
| Static files | Served from the Composer folder only; paths that leave it give 404. |
| Agents | Requests made from Composer start the configured agent command, which can only propose. Proposals are accepted or rejected by a person. |

## Linking into Composer

Everything goes in the URL fragment, so it stays in the browser:

| Fragment | Opens |
|---|---|
| `#mode=quick` (`source`, `dialogue`, `concept`, `longform`) | A new document in that mode |
| `#mode=source&url=…&title=…&text=…` | A source with the page address, title and a quoted selection (the browser extension uses this) |
| `#file=<record-id>` | A new capture filed under that record |
| `#open=<record-id>` | That record |
| `#article=<article-id>` | The manuscript behind a Convergency article (Convergency's private editorial links) |
| `#view=hub` | The news hub (`hub.html`); `tab=channels&piece=<manuscript-id>` opens a piece's channel texts |
| `#pair=<code>` | Pairing; can be combined with any of the above |

`cortex composer link [--mode m] [--text t] [--title t] [--url u] [--file id] [--open id] [--article id]`
prints such a link with a fresh pairing code.

## Routes

All under `/api/v1/`, JSON in and out, a session token required except for `health` and `pair`.

| Route | Purpose |
|---|---|
| `GET health` | `{"ok": "true", "api": "1", "database": "<16 hex>"}`: `database` fingerprints the database file, so the app can tell when the server on the port uses another database |
| `POST pair` `{code, name}` | `201 {token}`; 401 for an unknown, used or expired code |
| `GET me` | API version and whether an agent command is configured |
| `GET vocabulary` | Kinds with their fields, relations, epistemic statuses, and `slugPattern`: the slug rule approval enforces (a JavaScript-compatible regular expression) |
| `GET search?q=&kinds=&limit=` | Full-text search, same syntax as the CLI |
| `GET records?kinds=&limit=` | Recently changed records |
| `POST records` | Create. `{quick: true, body}` parses like quick capture (`theory: …`, `#tag`, `!2`); otherwise `{kind, title, body, fields, tags, mode}`. `filed: [{id, relation}]` links it. Origin is `composer`; sources start unverified; `publication` records are refused. |
| `GET records/:id` | The record, its connections in both directions and proposals that affect it |
| `PUT records/:id` | Update. Requires `version`; a stale version gives `409 {current}` and changes nothing. `reason: "conflict"` saves over a newer version on purpose (Keep mine) and keeps the other in history; `"checkpoint"` names a version. |
| `GET records/:id/revisions`, `GET revisions/:id` | History, and one revision with its text |
| `POST records/:id/checkpoint` `{label}` | Keep a named version |
| `POST records/:id/submit-for-review` `{version}` | Draft manuscript → Review. Requires `version` (stale gives `409 {current}`); a manuscript that is not a Draft gives 422 and changes nothing. It cannot approve or publish. |
| `POST records/:id/ask` `{question, version}` | Research dialogue: appends the question and starts an agent request; the answer arrives as a proposal |
| `POST records/:id/verify` `{version}` | A person checked this source against the original. Version-checked; sources only |
| `POST links` `{from, to, relation}` | Connect two records |
| `GET graph/:id?depth=1\|2` | Neighbourhood for the canvas (at most 120 nodes) |
| `GET citations?q=` | Sources that can be cited, with citation keys and verification state |
| `POST render` `{recordID?, title, body, fields}` | Manuscript preview: HTML (raw HTML in Markdown is escaped), bibliography, unresolved keys, unverified sources, words, outline |
| `GET filing-targets` | Convergence points, dossiers, theses, manuscripts, newsletter editions, questions, hypotheses |
| `POST agent-requests` `{instruction, recordIDs, mode}` | Ask an agent with this context |
| `GET agent-requests/:id` | A request and its proposals |
| `GET proposals?record=\|request=` | Pending proposals |
| `POST proposals/:id/accept\|reject` | A person's decision, as in the app's Review |
| `GET articles/:article-id` | The publication record and manuscript behind a Convergency article |
| `GET publication/:id` | Read-only publication state and checks for a manuscript: `status`, `approvedAt`, `revisionNumber`, `publishedAt`, `publicURL`, `awaitingConfirmation`, `issues: [{severity: blocking\|warning, message}]` |
| `GET slug-suggestion?title=` | `{slug}`: the slug the app's **Suggest** button would make for this title |

## News hub

`web/composer/hub.html` shows news, saved pages, a map of all records, channel texts and sources. News lives in
`news.sqlite` beside the database: a stream that comes and goes, so it stays out of search, the inbox and backups.
Keeping an item makes it a record. The process that serves the port checks all sources every half hour.

Only public web addresses are fetched (never this Mac or its network, also after a redirect), without cookies and with a
size limit. Pages are reduced to plain text; pictures are recognised by their bytes, stored and served by CORTEX.

| Route | Purpose |
|---|---|
| `GET news` | The stream (45 days), watches, and when it was refreshed |
| `POST news/refresh` | Check all sources now |
| `POST news/items` `{url}` | An item for any address; fetches the page |
| `GET news/items/:id` | An item and its article: `state` is empty, `waiting`, `ok` or `failed` |
| `PUT news/items/:id` `{read, hidden}` | Mark it |
| `POST news/items/:id/fetch` | Fetch the article |
| `GET news/items/:id/image` | Its picture; 202 while it is being fetched |
| `POST news/items/:id/keep` \| `unkeep` | Bookmark (a Link record), or archive the bookmark |
| `GET news/items/:id/links`, `POST news/items/:id/links` `{to, relation}` | What the article is connected to; connect it to any record (default relation `related`). The article is bookmarked first when it was not kept yet |
| `POST news/items/:id/links/remove` `{link}` | Remove a connection made from the article |
| `POST news/items/:id/draft` `{new}` | Turns the page into an unverified source and returns a Draft manuscript that cites it: the one already begun, unless `new` |
| `GET news/saved`, `POST news/saved/:record/archive` | Sources, links and quotations; put a bookmark away |
| `POST news/draft` `{recordID, new}` | The same draft, from a saved record |
| `GET news/map` | Records (at most 700, newest first) and the links between them |
| `GET news/feeds`, `PUT news/feeds/:id` `{title, topic, enabled}` | Sources |
| `POST news/feeds` `{url, topic}` → `{job}`, `GET news/feeds/jobs/:job` | Add a site: its feed is looked up, else its news page is read |
| `POST news/watches` `{name, words}`, `POST news/watches/:id/remove` | Words to watch for |
| `GET news/radars` | Radars, all their findings (most relevant and urgent first), sources, and when they were read |
| `POST news/radars`, `PUT news/radars/:id` `{name, question, strong, words, without, places, feeds}` | Make or change a radar. Undecided live findings are looked up again |
| `POST news/radars/:id/remove` | Remove a radar with its findings; records made from them stay |
| `POST news/feeds` `{url, radar}` | Add a source for one radar only. Also takes a `jobs.ashbyhq.com` board |
| `POST news/signals/:id/accept` `{kind}` | `research` makes a Market Research record, `opportunity` an Opportunity (a Tender when it comes from TenderNed) |
| `POST news/signals/:id/dismiss` \| `restore` | Put a finding aside, or back |
| `GET news/channels/:manuscript`, `PUT news/channels/:manuscript/:channel` `{text}` | Texts per channel. An empty text goes back to the prepared one. Sending is done in the app's Publications screen, after approval |

Errors are `{"error": "…"}` with a fitting status: 400 bad input, 401 not signed in, 403 cross-origin,
404 unknown, 409 version conflict, 421 unknown host, 422 refused by the store or the workflow.


### Radars

A radar is a standing question with its own words and sources. One of its `strong` words is enough for a match, of the other
`words` it takes two, and anything with a word from `without` is left out. Words match whole; `informatiebeheer*` also finds
longer ones. Sources added for a radar stay out of the News stream. A TenderNed correction moves the closing date of the
finding it belongs to.

`cortex radars import <file.json>` brings in radars and researched findings; importing again updates them and keeps your decisions:

```json
{"radars": [{"id": "tender", "name": "Tender", "question": "…", "strong": ["iPaaS"], "words": ["software", "data"], "without": [],
  "feeds": [{"url": "https://…", "title": "…", "kind": "feed"}], "topics": [], "places": [{"title": "…", "url": "https://…"}],
  "findings": [{"url": "https://…", "title": "…", "why": "…", "next": "…", "uncertain": "…", "deadline": "2027-01-29",
                "published": "2026-12-18", "source": "…", "reference": "tenderned:123456"}]}]}
```

Source kinds: `feed`, `page`, `models`, `tenders` (TenderNed's public list) and `jobs` (Ashby). `topics` follows News sources by topic.
Findings stay undecided until someone accepts or dismisses them in the hub.

## Moving to a hosted API

This contract is meant to survive the move to the authenticated Azure API in
[ARCHITECTURE.md](ARCHITECTURE.md): the routes, the version checks and the "no publishing here" rule
stay; loopback and pairing would be replaced by the organisation's sign-in.
