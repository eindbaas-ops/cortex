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

    # Where CORTEX serves Composer; its Pieces page is shown in a frame (Composer allows only 127.0.0.1:8790).
    composer: str = os.environ.get("EXPLORER_COMPOSER_URL", "http://127.0.0.1:4310").rstrip("/")

    def integrations(self) -> list[dict]:
        """What the Explorer is connected to, as it really is right now."""
        from . import llm, writing
        def flag(name):
            return os.environ.get(name, "off").lower() in ("1", "on", "true")
        ai = llm.status()
        db = writing.db_path()
        return [
            {"key": "claude", "label": "Claude", "enabled": ai["provider"] != "off",
             "state": {"claude-code": f"Claude Code on this machine ({ai['model']})", "anthropic": f"Anthropic API ({ai['model']})",
                       "ollama": f"a model on this computer ({ai['model']})", "off": "not set up"}[ai["provider"]],
             "note": (ai["billing"] or "") + " Runs only when you ask, from Ask or Draft requirements."},
            {"key": "cortex", "label": "CORTEX code", "enabled": True, "state": "read from the repository",
             "note": "Components, tests and schema are read from your Cortex repository; the repository is never written."},
            {"key": "writing", "label": "Your writing", "enabled": False, "state": "kept out" if not writing.enabled() else "visible (read-only)",
             "note": "Your manuscripts stay in CORTEX. Pieces shows Composer in a frame; the Explorer cannot read or keep that text. Set EXPLORER_WRITING=on to see their stages here; nothing is ever copied."
                     if not writing.enabled() else f"Writing reads {db} read-only; nothing is copied into the Explorer."},
            {"key": "law", "label": "Dutch and EU law", "enabled": True, "state": "official open data",
             "note": "Laws, versions and court decisions come from the government, EU and courts' own open-data services."},
            {"key": "github", "label": "GitHub", "enabled": False, "state": "drafts only",
             "note": "The Explorer drafts issues; you send them yourself."},
            {"key": "n8n", "label": "n8n", "enabled": flag("EXPLORER_N8N"), "state": "not connected",
             "note": "Workflows are modelled here, not called."},
        ]


settings = Settings()
