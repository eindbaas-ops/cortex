# Target architecture

Where CORTEX is heading: private interfaces feed one authenticated CORTEX API on private Azure
infrastructure, and editorial approval is the only route from there to the public research journal.

```mermaid
flowchart TD
    subgraph CLIENTS["Private interfaces"]
        MAC["macOS Composer"]
        CLIP["Web Clipper / Capture"]
        WEB["Optional Cloud Composer"]
    end

    MAC --> API["Authenticated CORTEX API"]
    CLIP --> ING["n8n Ingestion"]
    WEB --> API
    ING --> API

    subgraph AZURE["Azure · Private infrastructure"]
        API --> DB[("Research database")]
        API --> BLOB[("Document storage")]
        API --> IDX[("Private search index")]
        API --> AI["Microsoft Foundry"]
        LIB["Editorial Custodian"] --> API
    end

    API --> APPROVE{"Editorial approval"}
    APPROVE --> PUB["n8n Publication Workflow"]

    subgraph PUBLIC["Public infrastructure"]
        PUB --> PDB[("Published content")]
        PUB --> PIDX[("Public retrieval index")]
        PDB --> JOURNAL["Research Journal · Web App"]
        PIDX --> GUIDE["Public AI Research Guide"]
        GUIDE --> JOURNAL
    end
```

## What exists today

| Component | Status |
| --- | --- |
| macOS Composer | Built: the CORTEX app (`CortexApp`), plus the web Composer it serves on 127.0.0.1 (`web/composer`) |
| Research database | Local only: SQLite with FTS5 on this Mac (`CortexStore`) |
| Document storage | Local only: attachments in the app's support folder |
| Private search index | Local only: SQLite FTS5 |
| Editorial approval | Built: Draft → Review → Approved → Published → Revised, with exact-payload preview and SHA-256 approval (`CortexPublish`) |
| n8n Publication Workflow | Client side built: versioned payload, authenticated webhook, retries, idempotency; dry run until an endpoint is configured |
| Authenticated CORTEX API | Built locally: loopback HTTP API with browser pairing and session tokens (`CortexServer`, [API.md](API.md)), served by the app or `cortex serve`. No publishing, approval or deletion routes. The `cortex` CLI remains the agent surface ([AGENTS.md](AGENTS.md)) |
| Web Clipper / n8n Ingestion | Clipper built: the CORTEX Capture browser extension (`extensions/cortex-capture`) opens the local Composer with the page and selection. n8n ingestion not built |
| News hub | Built: feeds, article text, saved pages, map and channel texts (`CortexNews`, `web/composer/hub.html`), served with Composer |
| Optional Cloud Composer | Not built. The web Composer is local-only today; hosting it needs the API on private infrastructure first |
| Azure hosting, Microsoft Foundry | Not built |
| Editorial Custodian | Not built. Agents can already propose changes for review through the CLI |
| Public content, retrieval index, AI research guide, journal web app | Not built. They belong on the n8n side, outside this repository |
