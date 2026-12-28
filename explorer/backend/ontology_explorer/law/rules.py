"""Which articles already exist as executable rules.

The Dutch government's regelrecht project writes laws as YAML that an engine can run. When EXPLORER_RULES_DIR points
at a checkout of such rules on this machine, the Explorer shows which articles have them. It reads names, article
numbers and dates only; nothing is copied, and the files are never written.
"""
from __future__ import annotations

import os
import re
import time
from pathlib import Path

_cache: tuple[float, str, dict] = (0.0, "", {})


def index() -> dict[tuple[str, str], list[dict]]:
    """{(law, article): [{file, valid_from}]}, re-read at most once a minute."""
    global _cache
    root = os.environ.get("EXPLORER_RULES_DIR", "").strip()
    if not root or not Path(root).is_dir():
        return {}
    at, was, found = _cache
    if was == root and time.monotonic() - at < 60:
        return found
    found = {}
    for f in sorted(Path(root).rglob("*.yaml")):
        if any(p in ("node_modules", ".git") for p in f.parts) or f.stat().st_size > 20_000_000:
            continue
        text = f.read_text(encoding="utf-8", errors="replace")
        law = re.search(r"^bwb_id:\s*['\"]?(BWB\w+)", text, re.M)
        if not law or "machine_readable:" not in text:
            continue
        start = re.search(r"^valid_from:\s*['\"]?(\d{4}-\d{2}-\d{2})", text, re.M)
        number = None
        for m in re.finditer(r"^\s*-\s+number:\s*['\"]?([^'\"\n]+)|^\s+(machine_readable):", text, re.M):
            if m.group(1):
                number = m.group(1).strip()
            elif number:
                e = {"file": str(f.relative_to(root)), "valid_from": start.group(1) if start else None}
                at_ = found.setdefault((law.group(1), number.lower()), [])
                if e not in at_:
                    at_.append(e)
    _cache = (time.monotonic(), root, found)
    return found


def for_article(law: str, number: str) -> list[dict]:
    return index().get((law, number.lower()), [])
