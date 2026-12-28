"""Naming a legal provision.

    <law>/<article>[/<paragraph>[/<part> ...]][@<date>]

    BWBR0005537/6:7            Awb article 6:7, as it stands today
    BWBR0005537/6:7@2020-03-01 the same article on 1 March 2020
    BWBR0004581/4/1            Wahv article 4, paragraph 1
    32016R0679/15/1/a          GDPR article 15(1)(a)
    32016R0679/overweging:63   GDPR recital 63
    BWBR0004581/bijlage        an annex
    ECLI:NL:HR:2024:1          a decision keeps its ECLI

People may also type "Awb 6:7", "artikel 4 lid 1 Wahv" or "art. 6:7 Awb"; names are resolved against the loaded laws.
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import date
from urllib.parse import quote, unquote

from ..core import ApiError

LAW_ID = re.compile(r"^(BWB[RVW]\d{4,7}|[1-9]\d{4}[A-Z]{1,2}\d{4}(?:\(\d+\))?)$")
ECLI = re.compile(r"^ECLI:[A-Z]{2}:[A-Z0-9]+:\d{4}:[A-Z0-9.]+$", re.I)
ART = r"\d+[a-z]{0,4}(?:[:.]\d+[a-z]{0,4})*"


@dataclass(frozen=True)
class Ref:
    law: str
    article: str = ""
    part: str = ""          # "1/a"
    on: date | None = None

    def __str__(self) -> str:
        s = self.law
        if self.article:
            s += "/" + quote(self.article, safe=": ")
        if self.part:
            s += "/" + self.part
        return s + (f"@{self.on.isoformat()}" if self.on else "")


def parse_date(s: str | None) -> date | None:
    if not s:
        return None
    try:
        return date.fromisoformat(str(s).strip())
    except ValueError:
        raise ApiError(422, "bad_date", f"'{s}' is not a date. Write it as 2026-12-28.")


def clean_part(s: str) -> str:
    """'1', 'a.', '1°.' -> '1', 'a', '1°'"""
    return re.sub(r"[.)\s]+$", "", re.sub(r"^[(\s]+", "", s or "")).strip()


def parse(text: str, lookup=None) -> Ref:
    """Read a reference. `lookup(name) -> law id or None` resolves names such as Awb."""
    raw = " ".join((text or "").split())
    if not raw:
        raise ApiError(422, "bad_reference", "Give a law and an article, for example Awb 6:7.")
    m = re.match(r"^(.*)@(\d{4}-\d{2}-\d{2})$", raw)
    on = parse_date(m.group(2)) if m else None
    body = (m.group(1) if m else raw).strip()
    head, _, rest = body.partition("/")
    law = head.strip().upper() if LAW_ID.match(head.strip().upper()) else (lookup(head.strip()) if lookup and rest else None)
    if law:
        bits = [unquote(b).strip() for b in rest.split("/")] if rest else []
        return Ref(law, bits[0] if bits else "", "/".join(clean_part(b) for b in bits[1:] if b), on)
    # spoken forms
    t = re.sub(r"\b(artikel|art\.?)\s*", " ", body, flags=re.I)
    lid = re.search(r"(?:,\s*)?\blid\s+(\d+[a-z]?)", t, re.I)
    ond = re.search(r"(?:,\s*)?(?:\bonder(?:deel)?|\bsub)\s+([a-z]{1,2}|\d+)\b", t, re.I)
    for x in (ond, lid):
        if x:
            t = t.replace(x.group(0), " ")
    t = re.sub(r"\b(van de|van het|van)\b", " ", t, flags=re.I)
    part = "/".join(x.group(1).lower() for x in (lid, ond) if x)
    t = " ".join(t.replace(",", " ").split())
    for pat, order in ((rf"^(.+?)\s+({ART})$", (1, 2)), (rf"^({ART})\s+(.+)$", (2, 1))):
        m = re.match(pat, t, re.I)
        if m:
            name, art = m.group(order[0]), m.group(order[1])
            law = name.upper() if LAW_ID.match(name.upper()) else (lookup(name) if lookup else None)
            if law:
                return Ref(law, art, part, on)
    law = lookup(t) if lookup and t else None
    if law:
        return Ref(law, "", "", on)
    raise ApiError(404, "unknown_law", f"No loaded law matches '{raw}'. Add the law first, or use its official number.")


def official_url(law: str, article: str = "", part: str = "", on: date | None = None, label: str = "") -> str:
    if law.startswith("BWB"):
        bits = part.split("/") if part else []
        u = f"https://wetten.overheid.nl/jci1.3:c:{law}"
        if article and not article.startswith(("bijlage", "tekst", "aanhef")):
            u += f"&artikel={quote(article, safe=':')}"
            if bits and bits[0].isdigit():
                u += f"&lid={bits[0]}"
        d = (on or date.today()).isoformat()
        return u + f"&z={d}&g={d}"
    celex = label if re.match(r"^0\d{4}", label or "") else law
    return f"https://eur-lex.europa.eu/legal-content/NL/TXT/?uri=CELEX:{quote(celex, safe='')}"
