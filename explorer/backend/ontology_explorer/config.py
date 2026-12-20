from __future__ import annotations

import os
from dataclasses import dataclass


@dataclass
class Settings:
    product_name: str = os.environ.get("EXPLORER_PRODUCT_NAME", "Ontology Explorer")
    default_actor: str = os.environ.get("EXPLORER_DEFAULT_ACTOR", "ramon")

    def integrations(self) -> list[dict]:
        """External integrations and their state. None is contacted by the core Explorer."""
        def flag(name):
            return os.environ.get(name, "off").lower() in ("1", "on", "true")
        return [
            {"key": "composer", "label": "Composer", "state": "local adapter (fixture contract)",
             "enabled": False, "note": "Selections arrive through POST /composer/selection; no live Composer connection."},
            {"key": "cortex", "label": "Native CORTEX", "state": "reference only", "enabled": False,
             "note": "Explorer stores CORTEX IDs as source references and never writes to cortex.sqlite."},
            {"key": "n8n", "label": "n8n", "state": "disabled", "enabled": flag("EXPLORER_N8N"),
             "note": "Modelled in the design only. No workflow is called."},
            {"key": "ollama", "label": "Ollama / local models", "state": "disabled", "enabled": flag("EXPLORER_OLLAMA"),
             "note": "Not required. The core works with Ollama stopped."},
            {"key": "github", "label": "GitHub engineering queue", "state": "preview only", "enabled": False,
             "note": "Request previews create no issue and dispatch no agent."},
            {"key": "paperclip", "label": "Paperclip", "state": "not connected", "enabled": False,
             "note": "Status would be reflected by reference only."},
        ]


settings = Settings()
