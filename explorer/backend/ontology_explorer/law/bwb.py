"""Dutch regulations from the Basiswettenbestand (published by the government under CC0).

manifest.xml lists every version with the days it applied and the days it was the published one. Each version is one
XML file. The parser keeps the whole text: articles become units, and whatever stands outside articles (annexes,
preamble, circulars without articles) becomes units of its own. `coverage` reports the share that was kept.
"""
from __future__ import annotations

import re
import xml.etree.ElementTree as ET

from ..core import ApiError
from . import net, refs
from .units import Unit, letters, squash

REPO = "https://repository.officiele-overheidspublicaties.nl/bwb"
SRU = "https://zoekservice.overheid.nl/sru/Search"
LICENCE = "CC0 1.0 (Basis Wetten Bestand, data.overheid.nl)"
SKIP = {"meta-data", "bwb-inputbestand", "bwb-wijzigingen", "redactionele-correcties", "redactie"}
BLOCKS = {"al", "lijst", "table", "lid", "tussenkop", "plaatje", "formule", "citaat", "definitielijst", "artikel"}


def _txt(el, tag: str) -> str:
    x = el.find(f".//{tag}")
    return squash("".join(x.itertext())) if x is not None else ""


def manifest(law: str) -> list[dict]:
    r = net.get(f"{REPO}/{law}/manifest.xml")
    root = ET.fromstring(r.content)
    out = []
    for e in root.iter("expression"):
        item = next((i for i in e.iter("item") if i.get("label", "").endswith(".xml") and i.get("_deleted") != "true"), None)
        frm = _txt(e, "datum_inwerkingtreding")
        if item is None or not frm:
            continue
        label = e.get("label")
        out.append({"label": label, "valid_from": frm, "valid_to": _txt(e, "einddatum") or "9999-12-31",
                    "visible_from": _txt(e, "zichtdatum_start") or frm, "visible_to": _txt(e, "zichtdatum_eind") or "9999-12-31",
                    "sha512": _txt(e, "hashcode"), "bytes": int(_txt(e, "size") or 0) or None, "url": f"{REPO}/{law}/{label}/xml/{item.get('label')}", "authentic": True})
    return out


def _records(xml: bytes) -> tuple[int, list[dict]]:
    root = ET.fromstring(xml)
    ns = lambda t: t.rsplit("}", 1)[-1]
    total, out = 0, []
    for e in root.iter():
        if ns(e.tag) == "diagnostic":  # the service answers 200 when it rejects a query; that is not "nothing found"
            raise ApiError(502, "source_unavailable", "The government's search service rejected the query: " + squash(" ".join(e.itertext())))
        if ns(e.tag) == "numberOfRecords":
            total = int(e.text or 0)
        if ns(e.tag) != "record":
            continue
        d: dict = {"areas": []}
        for x in e.iter():
            t, v = ns(x.tag), squash(x.text or "")
            if t in ("identifier", "title", "type", "authority") and v:
                d.setdefault(t, v)
            elif t == "rechtsgebied" and v:
                d["areas"].append(v)
        if d.get("identifier"):
            out.append(d)
    return total, out


def sru(query: str, start: int = 1, size: int = 50) -> tuple[int, list[dict]]:
    r = net.get(SRU, params={"operation": "searchRetrieve", "version": "1.2", "x-connection": "BWB",
                             "query": query, "startRecord": start, "maximumRecords": size})
    return _records(r.content)


def find_by_title(words: str, on: str, size: int = 15) -> list[dict]:
    w = re.sub(r'["\\]', " ", words).strip()
    if not w:
        return []
    _, recs = sru(f'overheidbwb.titel all "{w}" and overheidbwb.geldigheidsdatum={on} and overheidbwb.zichtdatum={on}', size=size)
    seen = {}
    for r in recs:
        seen.setdefault(r["identifier"], r)
    return list(seen.values())


def names(law: str) -> dict:
    """Citation title and abbreviations, from the top of the law's information file."""
    s = net.head_of(f"{REPO}/{law}/{law}.WTI")
    s = s.split("<wijzigingen", 1)[0]
    m = re.search(r"<citeertitel [^>]*>([^<]+)", s)
    return {"short_title": squash(m.group(1)) if m else "",
            "abbreviations": sorted({squash(a) for a in re.findall(r"<afkorting>([^<]+)", s) if squash(a)},
                                     key=lambda a: (len(a) > 3 and a.isupper(), len(a), a))}  # Wahv before WAHV


def describe(law: str) -> dict:
    _, recs = sru(f"dcterms.identifier={law}", size=1)
    r = recs[0] if recs else {}
    return {"id": law, "system": "bwb", "type": r.get("type", ""), "title": r.get("title", ""), "authority": r.get("authority", ""),
            "areas": sorted(set(r.get("areas", []))), "source_url": f"https://wetten.overheid.nl/{law}",
            "notes": {"licence": LICENCE}, **names(law)}


# ---------------------------------------------------------------- one version

def _jci(doc: str) -> str:
    """jci1.3:c:BWBR0001840&hoofdstuk=5&artikel=107&lid=2&z=...&g=... -> BWBR0001840/107/2 (dates dropped)"""
    m = re.search(r":[cv]:(?:BWB:)?(BWB[RVW]\d{4,7})", doc or "")
    if not m:
        return ""
    q = dict(re.findall(r"&(\w+)=([^&]*)", doc))
    art = q.get("artikel", "").replace("%3A", ":")
    return str(refs.Ref(m.group(1), art, q.get("lid", "") if art else ""))


def _inline(el, u: Unit) -> str:
    """Text of an element, without metadata; collects the links the legislator made."""
    out = [el.text or ""]
    for c in el:
        if c.tag not in SKIP:
            t = _inline(c, u)
            if c.tag in ("extref", "intref"):
                r = _jci(c.get("doc", ""))
                if r and not any(x["ref"] == r and x["text"] == squash(t) for x in u.refs):
                    u.refs.append({"ref": r, "text": squash(t)})
            out.append((" " if c.tag in ("al", "entry", "li") else "") + t)
        out.append(c.tail or "")
    return "".join(out)


def _table(el, u: Unit) -> None:
    """Rows become parts with cells; the title above a table and the notes below it stay ordinary text around them."""
    if el.tag != "tgroup":
        if el.find(".//tgroup") is None:
            u.add(_inline(el, u))
            return
        u.add(el.text or "")
        for c in el:
            if c.tag not in SKIP:
                _table(c, u)
            u.add(c.tail or "")
        return
    cols = [c.get("colname") for c in el.findall("colspec")]
    heads = {id(row) for h in el.findall("thead") for row in h}
    for row in el.iter("row"):
        cells = [""] * max(len(cols), 1)
        free = 0
        for e in row.findall("entry"):
            name = e.get("colname") or e.get("namest")
            i = cols.index(name) if name in cols else free
            while i >= len(cells):
                cells.append("")
            cells[i] = squash(f"{cells[i]} {_inline(e, u)}")
            free = i + 1
        u.add_row(cells, head=id(row) in heads)


def _blocks(el, u: Unit, ref: str = "", label: str = "", level: int = 0) -> None:
    """Turn the content of an article, paragraph or list item into parts. The first text takes the label."""
    pending = label
    def text(t):
        nonlocal pending
        if squash(t) or pending:
            u.add(t, ref, pending, level)
            pending = ""
    text(el.text or "") if squash(el.text or "") else None
    for c in el:
        if c.tag in SKIP or c.tag in ("kop", "lidnr", "li.nr"):
            pass
        elif c.tag == "lid":
            n = squash("".join(c.find("lidnr").itertext())) if c.find("lidnr") is not None else ""
            text("") if pending else None
            _blocks(c, u, refs.clean_part(n), n, level)
        elif c.tag == "lijst":
            text("") if pending else None
            for li in c.findall("li"):
                nr = li.find("li.nr")
                n = squash("".join(nr.itertext())) if nr is not None else ""
                key = refs.clean_part(n)
                bullet = not re.match(r"^[\w°]+$", key)
                _blocks(li, u, ref if bullet else (f"{ref}/{key}" if ref else key), n, level + 1)
        elif c.tag == "table" or (c.tag != "al" and c.find(".//tgroup") is not None and c.find(".//al") is None):
            text("") if pending else None
            _table(c, u)
        elif any(d.tag in ("lijst", "lid", "table") for d in c.iter() if d is not c):
            head = c.find("kop")
            if head is not None:
                text(_inline(head, u))
            text("") if pending else None
            _blocks(c, u, ref, "", level)
        else:
            text(_inline(c, u))
        if squash(c.tail or ""):
            text(c.tail)
    if pending:
        u.add("", ref, pending, level)


def _kop(el) -> tuple[str, str, str]:
    k = el.find("kop")
    if k is None:
        return "", "", ""
    f = lambda t: squash(" ".join("".join(x.itertext()) for x in k.findall(t)))
    # treaties carry the title in the other authentic language as a subtitle
    return f("label"), f("nr"), " / ".join(x for x in (f("titel"), f("subtitel")) if x)


def _unit(el, kind: str, section: str) -> Unit:
    label, nr, title = _kop(el)
    if kind == "artikel":
        full = el.get("label") or squash(f"{label} {nr}")
        number = refs.clean_part(nr) or squash(re.sub(r"^\s*artikel\s*", "", full, flags=re.I))
    else:
        full = squash(f"{label} {nr}") or ("" if kind == "tekst" else kind.capitalize())
        number = (refs.clean_part(nr) if kind == "tekst" else squash(f"{kind} {nr}").lower()) if nr else kind
    u = Unit(kind, number, full, title, el.get("status") or "goed", el.get("inwerking") or None, el.get("bron") or "", section,
             named=bool(kind == "artikel" or label or nr))
    k = el.find("kop")
    if k is not None:
        _inline(k, u)
    _blocks(el, u)
    return u


def parse(xml: bytes) -> tuple[list[Unit], float]:
    root = ET.fromstring(xml)
    w = root.find("wetgeving") if root.tag != "wetgeving" else root
    if w is None:
        w = root
    units: list[Unit] = []
    heads = 0

    def visit(el, section: str) -> None:
        nonlocal heads
        if el.tag in SKIP:
            return
        if el.tag == "artikel":
            units.append(_unit(el, "artikel", section))
            return
        split = [c for c in el.iter() if c is not el and (c.tag == "artikel" or (c.find("kop") is not None and c.tag not in BLOCKS))]
        if not split:
            kind = {"aanhef": "aanhef", "bijlage": "bijlage", "intitule": "opschrift", "wetsluiting": "ondertekening",
                    "regeling-sluiting": "ondertekening"}.get(el.tag, "tekst")
            u = _unit(el, kind, section)
            if u.parts or u.heading or u.named and u.label:
                units.append(u)
            return
        label, nr, title = _kop(el)
        if el.find("kop") is not None:
            here = squash(f"{label} {nr}")
            here = squash(f"{here}. {title}") if here and title else here or title
            heads += letters(label + nr + title)
            section = f"{section} › {here}" if section and here else here or section
        loose = ET.Element("tekst")
        def flush():
            nonlocal loose
            if len(loose):
                u = _unit(loose, "tekst", section)
                if u.parts:
                    units.append(u)
                loose = ET.Element("tekst")
        for c in el:
            if c.tag in SKIP or c.tag == "kop":
                continue
            if c.tag in BLOCKS and c.tag != "artikel":
                loose.append(c)
            else:
                flush()
                visit(c, section)
        flush()

    visit(w, "")
    # number the blocks that have no number of their own, so every unit can be addressed
    seen: dict[str, int] = {}
    for u in units:
        if u.kind == "artikel" or u.kind == "tekst" and u.number != "tekst":
            continue
        n = seen[u.number] = seen.get(u.number, 0) + 1
        if n > 1:
            u.number = f"{u.number} ({n})"

    def total(el) -> int:
        if el.tag in SKIP:
            return 0
        return letters(el.text) + sum(total(c) + letters(c.tail) for c in el)
    kept = heads + sum(letters(u.body()) - sum(b.count("|") for b in [u.body()] if any("cells" in p for p in u.parts)) +
                       letters(u.heading) + (letters(u.label) if u.named else 0) for u in units)
    t = total(w)
    return units, min(1.0, kept / t) if t else 1.0
