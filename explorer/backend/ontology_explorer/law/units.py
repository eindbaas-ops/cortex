"""Shared shapes: a unit is one article, annex, recital or other block of a law, with addressable parts."""
from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass, field


def squash(s: str) -> str:
    return re.sub(r"\s+", " ", (s or "").replace("ĳ", "ij").replace("Ĳ", "IJ")).strip()


@dataclass
class Unit:
    kind: str
    number: str = ""
    label: str = ""
    heading: str = ""
    status: str = "goed"
    since: str | None = None
    published_in: str = ""
    section: str = ""
    parts: list[dict] = field(default_factory=list)
    refs: list[dict] = field(default_factory=list)
    named: bool = True  # False when the source gives no name and the label is ours

    def add(self, text: str, ref: str = "", label: str = "", level: int = 0) -> None:
        text = squash(text)
        if text or label:
            self.parts.append({"ref": ref, "label": label, "text": text, "level": level})

    def add_row(self, cells: list[str], head: bool = False) -> None:
        cells = [squash(c) for c in cells]
        if any(cells):
            self.parts.append({"ref": "", "cells": cells, "level": 0, **({"head": True} if head else {})})

    def body(self) -> str:
        return "\n".join(" | ".join(c for c in p["cells"] if c) if "cells" in p
                         else squash(f"{p['label']} {p['text']}") for p in self.parts)

    def content_hash(self) -> str:
        return hashlib.sha256(json.dumps([self.kind, self.number, self.label, self.heading, self.status, self.since,
                                          self.published_in, self.parts, self.refs], ensure_ascii=False, sort_keys=True).encode()).hexdigest()


def compounds(text: str) -> str:
    """Words that Dutch leaves half written: "bezwaar- of beroepschrift" means bezwaarschrift too. The place where the
    second word splits is not marked, so every split is offered to the search index; wrong ones match nothing."""
    out = set()
    for a, b in re.findall(r"(\w{3,})-,? (?:en|of|dan wel|en/of) (?:\w+- (?:en|of) )?(\w{7,})", text):
        out |= {(a + b[k:]).lower() for k in range(2, len(b) - 3)}
    return " ".join(sorted(out))


def letters(s: str) -> int:
    return len(re.sub(r"\s+", "", s or ""))
