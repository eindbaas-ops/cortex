"""Court decisions from Rechtspraak Open Data, and which articles they rely on.

The service cannot search by article or by word, only by date, court and area of law. So decisions are loaded for a
chosen selection. The court's own list of cited provisions is used when present; it often is not, so citations are
also recognised in the text, and marked as found by us rather than stated by the court.
"""
from __future__ import annotations

import re
import xml.etree.ElementTree as ET

from . import net, refs
from .units import squash

FIND = "https://data.rechtspraak.nl/uitspraken/zoeken"
CONTENT = "https://data.rechtspraak.nl/uitspraken/content"
SUBJECTS = {k: f"http://psi.rechtspraak.nl/rechtsgebied#{v}" for k, v in {
    "bestuursrecht": "bestuursrecht", "belastingrecht": "bestuursrecht_belastingrecht", "civiel": "civielRecht",
    "strafrecht": "strafRecht"}.items()}
RS = "{http://www.rechtspraak.nl/schema/rechtspraak-1.0}"


def listing(frm: str, to: str, subject: str = "", court: str = "", limit: int = 100) -> tuple[int, list[str]]:
    params = [("max", limit), ("return", "DOC"), ("date", frm), ("date", to), ("sort", "DESC")]
    if subject:
        params.append(("subject", SUBJECTS.get(subject, subject)))
    if court:
        params.append(("creator", court if court.startswith("http") else
                       "http://standaarden.overheid.nl/owms/terms/" + court.replace(" ", "_")))
    s = net.get(FIND, params=params).content.decode("utf-8-sig")
    m = re.search(r"gevonden ECLI's: (\d+)", s)
    return int(m.group(1)) if m else 0, re.findall(r"<entry><id>([^<]+)</id>", s)


def fetch(ecli: str) -> dict:
    return parse(net.get(CONTENT, params={"id": ecli}).content)


def parse(xml: bytes) -> dict:
    root = ET.fromstring(xml)
    tag = lambda e: e.tag.rsplit("}", 1)[-1]
    d = {"ecli": "", "title": "", "court": "", "decided": None, "published": None, "case_number": "", "procedure": "",
         "areas": [], "modified": "", "meta_refs": []}
    for i, desc in enumerate(e for e in root.iter() if tag(e) == "Description"):
        for e in desc:
            t, v = tag(e), squash("".join(e.itertext()))
            if i == 0:
                if t == "identifier":
                    d["ecli"] = v
                elif t == "creator":
                    d["court"] = v
                elif t == "date":
                    d["decided"] = v[:10] or None
                elif t == "zaaknummer":
                    d["case_number"] = v
                elif t == "procedure":
                    d["procedure"] = d["procedure"] or v
                elif t == "subject":
                    d["areas"] = [x.strip() for x in v.split(";") if x.strip()]
                elif t == "modified":
                    d["modified"] = v
                elif t == "references":
                    for k, val in e.attrib.items():
                        m = re.search(r"(BWB[RVW]\d{4,7})(?:.*?artikel=([^&]+))?", val)
                        c = re.search(r"\b(3\d{4}[A-Z]\d{4})\b", val)
                        if m:
                            d["meta_refs"].append((m.group(1), (m.group(2) or "").replace("%3A", ":"), v))
                        elif c:
                            d["meta_refs"].append((c.group(1), "", v))
            elif t == "title":
                d["title"] = v
            elif t == "issued":
                d["published"] = v[:10] or None
    if d["title"].startswith(d["ecli"]):
        d["title"] = d["title"][len(d["ecli"]):].strip(" ,")

    def lines(el) -> list[str]:
        out = []
        for e in el.iter():
            if tag(e) in ("para", "title", "bridgehead"):
                if not any(tag(c) in ("para",) for c in e.iter() if c is not e):
                    s = squash("".join(e.itertext()))
                    if s:
                        out.append(s)
        return out
    summ = root.find(f"{RS}inhoudsindicatie")
    text = next((root.find(f"{RS}{t}") for t in ("uitspraak", "conclusie") if root.find(f"{RS}{t}") is not None), None)
    d["summary"] = " ".join(lines(summ)) if summ is not None else ""
    d["summary"] = "" if d["summary"] == "-" else d["summary"]
    d["body"] = "\n".join(lines(text)) if text is not None else ""
    d["url"] = f"https://uitspraken.rechtspraak.nl/details?id={d['ecli']}"
    return d


ORD = r"(?:eerste|tweede|derde|vierde|vijfde|zesde|zevende|achtste|negende|tiende|\d+(?:e|de|ste)?)"
FILL = re.compile(rf"\b(?:{ORD}\s+(?:en\s+{ORD}\s+)?(?:lid|leden)|(?:lid|leden)\s+\d+(?:\s*(?:,|en)\s*\d+)*|(?:aanhef|onder(?:deel|delen)?|sub)\b"
                  r"(?:\s+en\s+onder)?(?:\s+(?:[a-z]{1,2}|\d+)\b(?!\s*van))?)", re.I)
JOIN = re.compile(r"^(?:[\s,;()]|\b(?:en|of|juncto|jo|t/m|tot en met|van|de|het|artikel|artikelen|art)\b|\.(?=\s|$))*$", re.I)


def names_pattern(names: dict[str, str]) -> re.Pattern | None:
    ns = sorted((n for n in names if len(n) >= 3), key=len, reverse=True)
    return re.compile(r"(?<![\w-])(" + "|".join(re.escape(n) for n in ns) + r")(?![\w-])") if ns else None


def cited(text: str, names: dict[str, str], pattern: re.Pattern | None) -> dict[tuple[str, str], str]:
    """{(law, article): quote} for phrases such as "artikel 6:7 van de Awb" or "de artikelen 3:2 en 3:4 van de Awb"."""
    out: dict[tuple[str, str], str] = {}
    if pattern is None:
        return out
    for m in pattern.finditer(text):
        before = text[max(0, m.start() - 160):m.start()]
        k = max((x.start() for x in re.finditer(r"\b(?:artikel(?:en)?|art\.)\s", before, re.I)), default=None)
        if k is None:
            continue
        span = before[k:]
        plain = FILL.sub(" ", span)
        nums = re.findall(rf"(?<![\w:.]){refs.ART}(?![\w:])", plain)
        # only citation words may stand between "artikel" and the name of the law
        if not nums or not JOIN.match(re.sub(rf"(?<![\w:.]){refs.ART}(?![\w:])", " ", plain)):
            continue
        for n in nums:
            out.setdefault((names[m.group(1)], n), squash(span + m.group(1))[:200])
    return out
