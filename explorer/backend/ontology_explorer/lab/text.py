"""Deterministic text handling for bilingual (English/Dutch) retrieval: normalisation, tokens, phrases, amounts."""
from __future__ import annotations

import re
import unicodedata

STOP = set("""
a an and are as at be by can could do does for from has have how i if in into is it its may must of on or our
should so than that the their them then there these they this to was we what when where which who why will with
would you your any also only not no yes all per up down out over under within above below via than
de het een en of maar dan dat die dit deze is zijn was waren wordt worden mag mogen kan kunnen moet moeten
van voor met naar op in aan bij uit tot om als ook niet wel geen er hij zij ze we wij je jij u ons onze
wat wie welk welke waar wanneer hoe nodig zelf
count counts mean means tell know get ok please need needs needed require required requires done
an i
""".split())

TOKEN = re.compile(r"[a-z0-9]+")
AMOUNT = re.compile(r"(?:€|eur|euro)\s*([0-9][0-9.,]*)|([0-9][0-9.,]*)\s*(?:€|eur|euro)", re.I)


def fold(s: str) -> str:
    s = unicodedata.normalize("NFKD", s or "")
    return "".join(c for c in s if not unicodedata.combining(c)).lower()


def stem(t: str) -> str:
    """Light, predictable suffix stripping that works for both languages on this corpus."""
    if t.isdigit() or len(t) <= 4:
        return t
    for suf in ("ies", "ing", "ed", "en", "es", "s"):
        if t.endswith(suf) and len(t) - len(suf) >= 4:
            t = t[:-3] + "y" if suf == "ies" else t[: -len(suf)]
            break
    if t.endswith("e") and len(t) > 5:
        t = t[:-1]
    return t


def tokens(s: str, keep_stop: bool = False) -> list[str]:
    raw = TOKEN.findall(fold(s).replace("€", " "))
    out = []
    for t in raw:
        if not keep_stop and (t in STOP or len(t) < 2):
            continue
        out.append(stem(t))
    return out


def phrase(s: str) -> tuple[str, ...]:
    return tuple(tokens(s, keep_stop=False))


def contains_phrase(seq: list[str], ph: tuple[str, ...]) -> bool:
    if not ph:
        return False
    n = len(ph)
    return any(tuple(seq[i:i + n]) == ph for i in range(len(seq) - n + 1))


def parse_amount(txt: str) -> float | None:
    """Euro amount written as €3,200 / € 3.200 / 3200 EUR. Thousands separators in either convention."""
    m = AMOUNT.search(txt or "")
    if not m:
        return None
    s = (m.group(1) or m.group(2) or "").strip(".,")
    if re.fullmatch(r"[0-9]{1,3}([.,][0-9]{3})+", s):
        s = re.sub(r"[.,]", "", s)
    else:
        s = s.replace(",", ".")
    try:
        return float(s)
    except ValueError:
        return None


def amounts(txt: str) -> set[float]:
    """Every euro amount in a text."""
    return {v for m in AMOUNT.finditer(txt or "") if (v := parse_amount(m.group(0))) is not None}


def claim_mismatch(title: str, value, unit: str, passage: str) -> str | None:
    """A claim about an amount must say the same thing three times: in its wording, its value and its passage."""
    if not (unit or "").upper().startswith("EUR"):
        return None
    try:
        v = float(value)
    except (TypeError, ValueError):
        return None
    if v not in amounts(passage):
        return f"its value {money(v)} is not in the passage it cites"
    said = amounts(title)
    if said and v not in said:
        return f"its wording says {', '.join(money(x) for x in sorted(said))} but its value is {money(v)}"
    return None


def money(v: float) -> str:
    return f"€{v:,.0f}"
