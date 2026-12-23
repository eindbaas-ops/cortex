from __future__ import annotations

import os
from dataclasses import dataclass


@dataclass
class Settings:
    product_name: str = os.environ.get("EXPLORER_PRODUCT_NAME", "Ontology Explorer")
    default_actor: str = os.environ.get("EXPLORER_DEFAULT_ACTOR", "ramon")

    # Owner mode: this machine belongs to one person. Requests act as them; the only other identities a request
    # may take are the fictional practice personas, which can see nothing but the example workspaces.
    owner: str = os.environ.get("EXPLORER_OWNER", "").strip().lower()

    def integrations(self) -> list[dict]:
        """What the Explorer is connected to, as it really is right now."""
        from . import llm, writing
        def flag(name):
            return os.environ.get(name, "off").lower() in ("1", "on", "true")
        ai = llm.status()
        db = writing.db_path()
        desk = os.environ.get("EXPLORER_DESK_URL")
        return [
            {"key": "claude", "label": "Claude", "enabled": ai["provider"] != "off",
             "state": {"claude-code": f"Claude Code on this machine ({ai['model']})", "anthropic": f"Anthropic API ({ai['model']})",
                       "off": "not set up"}[ai["provider"]],
             "note": (ai["billing"] or "") + " Runs only when you ask, from Ask or Draft requirements."},
            {"key": "cortex", "label": "CORTEX", "enabled": bool(db), "state": "read-only" if db else "not found",
             "note": f"Writing reads {db} read-only; nothing is written to it." if db else "Set CORTEX_DB in explorer/local.env."},
            {"key": "composer", "label": "Composer", "enabled": bool(db), "state": "opens in your browser" if db else "not found",
             "note": "Open in Composer links to the Composer served by the CORTEX app."},
            {"key": "desk", "label": "Editorial desk", "enabled": bool(desk), "state": "link" if desk else "not set",
             "note": "Approval and publication happen on the desk, never here." if desk else "Set EXPLORER_DESK_URL in explorer/local.env."},
            {"key": "github", "label": "GitHub", "enabled": False, "state": "drafts only",
             "note": "The Explorer drafts issues; you send them yourself."},
            {"key": "n8n", "label": "n8n", "enabled": flag("EXPLORER_N8N"), "state": "not connected",
             "note": "Workflows are modelled here, not called."},
        ]


settings = Settings()
