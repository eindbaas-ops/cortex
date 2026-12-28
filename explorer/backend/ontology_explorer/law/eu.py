"""EU acts in Dutch from Cellar, the Publications Office's open repository (reuse allowed with the source named).

An act has its original text (authentic, in the Official Journal) and consolidated versions, one per date on which an
amendment took effect. Consolidated texts are made for information and have no legal force; every answer says so.
Formex XML is used where it exists. Older originals exist only as HTML and are read from that.
"""
from __future__ import annotations

import io
import re
import xml.etree.ElementTree as ET
import zipfile
from datetime import date, timedelta
from html.parser import HTMLParser

from . import net, refs
from .units import Unit, letters, squash

CELLAR = "https://publications.europa.eu/resource/celex/"
SPARQL = "https://publications.europa.eu/webapi/rdf/sparql"
LICENCE = "Reuse allowed with source named (European Union, Publications Office)"
PRE = "prefix cdm:<http://publications.europa.eu/ontology/cdm#> prefix xsd:<http://www.w3.org/2001/XMLSchema#> "
NLD = "<http://publications.europa.eu/resource/authority/language/NLD>"
TYPES = {"REG": "verordening", "DIR": "richtlijn", "DEC": "besluit", "DEC_ENTSCHEID": "besluit", "REG_IMPL": "uitvoeringsverordening",
         "REG_DEL": "gedelegeerde verordening", "TREATY": "verdrag"}


def sparql(q: str) -> list[dict]:
    r = net.get(SPARQL, params={"query": PRE + q}, headers={"Accept": "application/sparql-results+json"})
    return [{k: v["value"] for k, v in b.items()} for b in r.json()["results"]["bindings"]]


def describe(celex: str) -> dict:
    rs = sparql(f'select ?p ?o where {{?w cdm:resource_legal_id_celex "{celex}"^^xsd:string; ?p ?o. '
                "filter(?p in (cdm:resource_legal_date_entry-into-force, cdm:resource_legal_date_end-of-validity, "
                "cdm:work_date_document, cdm:work_has_resource-type))}")
    if not rs:
        return {}
    got: dict[str, list[str]] = {}
    for r in rs:
        got.setdefault(r["p"].rsplit("#", 1)[1], []).append(r["o"])
    t = sparql(f'select ?t where {{?w cdm:resource_legal_id_celex "{celex}"^^xsd:string. ?e cdm:expression_belongs_to_work ?w; '
               f"cdm:expression_uses_language {NLD}; cdm:expression_title ?t}}")
    kind = (got.get("work_has_resource-type") or [""])[0].rsplit("/", 1)[-1]
    force = sorted(d[:10] for d in got.get("resource_legal_date_entry-into-force", []))
    end = sorted(d[:10] for d in got.get("resource_legal_date_end-of-validity", []))
    notes = {"licence": LICENCE, "document_date": (got.get("work_date_document") or [""])[0][:10]}
    if len(force) > 1:
        notes["key_dates"] = force  # in force on the first; provisions start to apply on the later ones
    return {"id": celex, "system": "celex", "type": TYPES.get(kind, kind.lower()), "title": squash(t[0]["t"]) if t else celex,
            "short_title": "", "abbreviations": [], "authority": "Europese Unie", "areas": [],
            "source_url": refs.official_url(celex), "notes": notes, "_force": force, "_end": end[-1] if end else "9999-12-31"}


def versions(celex: str, info: dict) -> list[dict]:
    start = (info["_force"] or [info["notes"]["document_date"] or "1950-01-01"])[0]
    cons = sorted({r["c"] for r in sparql("select distinct ?c where {?w cdm:resource_legal_id_celex ?c. "
                                          f"filter(strstarts(str(?c), '0{celex[1:]}-'))}}")})
    rows = [(celex, start, True)] + [(c, max(f"{c[-8:-4]}-{c[-4:-2]}-{c[-2:]}", start), False) for c in cons]
    out = []
    for i, (c, frm, authentic) in enumerate(rows):
        nxt = rows[i + 1][1] if i + 1 < len(rows) else None
        to = (date.fromisoformat(nxt) - timedelta(days=1)).isoformat() if nxt else info["_end"]
        out.append({"label": c, "valid_from": frm, "valid_to": to, "visible_from": "0001-01-01", "visible_to": "9999-12-31",
                    "sha512": "", "bytes": None, "url": CELLAR + c, "authentic": authentic})
    return out


def fetch(celex: str) -> tuple[list[Unit], float | None]:
    r = net.get(CELLAR + celex, headers={"Accept": "application/zip;mtype=fmx4", "Accept-Language": "nld"}, missing_ok=True)
    if r is not None:
        z = zipfile.ZipFile(io.BytesIO(r.content))
        docs = [z.read(n) for n in sorted(z.namelist()) if n.endswith(".xml") and not n.endswith(".doc.xml")]
        if docs:
            return parse_formex(docs)
    r = net.get(CELLAR + celex, headers={"Accept": "text/html, application/xhtml+xml;q=0.9", "Accept-Language": "nld"})
    return parse_html(r.text)


# ---------------------------------------------------------------- Formex

QUOTES = {"201C": "“", "201D": "”", "201E": "„", "2018": "‘", "2019": "’", "00AB": "«", "00BB": "»"}
FMX_SKIP = {"BIB.INSTANCE", "INFO.CONSLEG", "INFO.PROD", "FAM.COMP", "TOC", "GR.MOD.ACT", "GR.CORRIG", "INCL.ELEMENT", "BIB.DOC"}


def _in(el, notes: list[str] | None) -> str:
    out = [el.text or ""]
    for c in el:
        if c.tag == "NOTE":
            if notes is not None:
                notes.append(squash(_in(c, None)))
        elif c.tag in ("QUOT.START", "QUOT.END"):
            out.append(QUOTES.get(c.get("CODE", ""), '"'))
        elif c.tag not in FMX_SKIP:
            out.append((" " if c.tag in ("P", "ALINEA", "TXT", "CELL", "NP", "ITEM") else "") + _in(c, notes))
        out.append(c.tail or "")
    return "".join(out)


HOLDERS = {"PARAG", "ALINEA", "LIST", "ITEM", "NP", "TBL", "GR.SEQ", "CONTENTS", "SUBDIV", "GR.TBL", "QUOT.S", "ROW", "CORPUS"}


def _fmx(el, u: Unit, notes: list[str], ref: str = "", label: str = "", level: int = 0) -> None:
    pending = label
    def text(t):
        nonlocal pending
        if squash(t) or pending:
            u.add(t, ref, pending, level)
            pending = ""
    if squash(el.text or ""):
        text(el.text)
    kids = list(el)
    if el.tag in ("ALINEA", "P", "TXT") and not any(d.tag in HOLDERS for d in el.iter() if d is not el):
        u.parts.pop() if squash(el.text or "") else None
        pending = label
        text(_in(el, notes))
        return
    for c in kids:
        if c.tag in FMX_SKIP or c.tag in ("TI.ART", "STI.ART", "NO.PARAG", "NO.P", "TITLE", "TI"):
            pass
        elif c.tag == "PARAG":
            n = squash(_in(c.find("NO.PARAG"), notes)) if c.find("NO.PARAG") is not None else ""
            _fmx(c, u, notes, refs.clean_part(n), n, level)
        elif c.tag == "ROW":
            u.add_row([_in(x, notes) for x in c.iter("CELL")], head=c.get("TYPE") == "HEADER")
        elif c.tag == "NP":
            n = squash(_in(c.find("NO.P"), notes)) if c.find("NO.P") is not None else ""
            key = refs.clean_part(n)
            ok = bool(re.match(r"^\w+$", key))
            text("") if pending else None
            _fmx(c, u, notes, (f"{ref}/{key}" if ref else key) if ok else ref, n, level + 1)
        elif any(d.tag in HOLDERS for d in c.iter()) and c.tag not in ("TXT",) or (c.tag == "TXT" and any(d.tag in HOLDERS for d in c.iter())):
            if c.tag in ("ALINEA", "P", "TXT", "ITEM", "LIST") or c.tag in HOLDERS or len(c):
                lab, pending = pending, ""
                _fmx(c, u, notes, ref, lab, level)
        else:
            text(_in(c, notes))
        if squash(c.tail or ""):
            text(c.tail)
    if pending:
        u.add("", ref, pending, level)


def parse_formex(docs: list[bytes]) -> tuple[list[Unit], float]:
    units: list[Unit] = []
    total = heads = 0

    def finish(u: Unit, notes: list[str]):
        for n in notes:
            u.add(n, "", "noot", 1)
        if u.parts or u.heading:
            units.append(u)

    def one(el, kind, number, label, heading, section):
        u, notes = Unit(kind, number, label, heading, section=section), []
        _fmx(el, u, notes)
        finish(u, notes)

    def visit(el, section):
        nonlocal heads
        t = el.tag
        if t in FMX_SKIP:
            return
        if t == "ARTICLE":
            label = squash(_in(el.find("TI.ART"), None)) if el.find("TI.ART") is not None else ""
            sti = " ".join(squash(_in(x, None)) for x in el.findall("STI.ART"))
            one(el, "artikel", re.sub(r"^\s*artikel\s*", "", label, flags=re.I).strip() or label or "enig", label or "Enig artikel", sti, section)
        elif t == "CONSID":
            no = el.find(".//NO.P")
            n = refs.clean_part(squash(_in(no, None))) if no is not None else str(1 + sum(u.kind == "overweging" for u in units))
            u, notes = Unit("overweging", f"overweging:{n}", f"Overweging {n}", section=section), []
            u.add(_in(el, notes), "", "", 0)
            finish(u, notes)
        elif t in ("ANNEX", "CONS.ANNEX") and el.find(".//ARTICLE") is None:
            ti = el.find("TITLE")
            title = squash(_in(ti, None)) if ti is not None else ""
            m = re.match(r"^(BIJLAGE(?:\s+[IVXLC]+[A-Za-z]?|\s+\d+)?)\b[\s.:–-]*(.*)$", title, re.I)
            label, head = (m.group(1), m.group(2)) if m else ("Bijlage", title)
            one(el, "bijlage", label.lower(), label.capitalize() if label.isupper() is False else label, head, section)
        elif any(d.tag in ("ARTICLE", "CONSID", "ANNEX", "CONS.ANNEX") for d in el.iter() if d is not el):
            ti = el.find("TITLE")
            if ti is not None and t in ("DIVISION", "ANNEX", "CONS.ANNEX"):
                bits = [squash(_in(x, None)) for x in ti]
                heads += letters("".join(bits))
                here = ". ".join(b for b in bits if b)
                section = f"{section} › {here}" if section else here
            if squash(el.text or ""):
                units.append(_loose("tekst", el.text, section))
            for c in el:
                if c.tag == "TITLE" and t in ("DIVISION", "ANNEX", "CONS.ANNEX"):
                    continue
                visit(c, section)
        else:
            txt = squash(_in(el, None))
            if txt:
                one(el, {"TITLE": "opschrift", "FINAL": "slot", "PREAMBLE.INIT": "aanhef", "PREAMBLE.FINAL": "aanhef"}.get(t, "tekst"),
                    {"TITLE": "opschrift", "FINAL": "slot"}.get(t, "aanhef" if t.startswith("PREAMBLE") else "tekst"), "", "", section)

    for d in docs:
        root = ET.fromstring(d)
        def tot(el):
            if el.tag in FMX_SKIP:
                return 0
            return letters(el.text) + sum(tot(c) + letters(c.tail) for c in el)
        total += tot(root)
        visit(root, "")
    _number(units)
    kept = heads + sum(_size(u) for u in units)
    return units, min(1.0, kept / total) if total else 1.0


def _loose(kind, text, section):
    u = Unit(kind, kind, "", section=section)
    u.add(text)
    return u


def _size(u: Unit) -> int:
    n = sum(letters("".join(p["cells"])) if "cells" in p else letters(p["text"]) + (0 if p["label"] == "noot" else letters(p["label"])) for p in u.parts)
    return n + letters(u.heading) + (letters(u.label) if u.kind in ("artikel", "bijlage") else 0)


def _number(units: list[Unit]) -> None:
    seen: dict[str, int] = {}
    for u in units:
        if u.kind in ("artikel", "overweging"):
            continue
        n = seen[u.number] = seen.get(u.number, 0) + 1
        if n > 1:
            u.number = f"{u.number} ({n})"


# ---------------------------------------------------------------- HTML (older originals)

class _Paras(HTMLParser):
    BLOCK = {"p", "div", "tr", "li", "h1", "h2", "h3", "h4", "td", "br"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.buf, self.skip = [], [], 0

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "head", "title"):
            self.skip += 1
        if tag in self.BLOCK:
            self.cut()

    def handle_endtag(self, tag):
        if tag in ("script", "style", "head", "title"):
            self.skip = max(0, self.skip - 1)
        if tag in self.BLOCK:
            self.cut()

    def handle_data(self, d):
        if not self.skip:
            self.buf.append(d)

    def cut(self):
        s = squash("".join(self.buf))
        if s:
            self.out.append(s)
        self.buf = []


def parse_html(html: str) -> tuple[list[Unit], float | None]:
    p = _Paras()
    p.feed(html)
    p.cut()
    units: list[Unit] = []
    u = Unit("aanhef", "aanhef", "")
    section, lid, want_heading = "", "", False
    for s in p.out:
        a = re.match(r"^Artikel\s+(\d+[a-z]?|\w+)\.?$", s, re.I)
        b = re.match(r"^BIJLAGE(\s+[IVXLC]+|\s+\d+)?$", s)
        h = re.match(r"^(HOOFDSTUK|TITEL|AFDELING|DEEL)\s+\S+", s)
        if a or b:
            units.append(u)
            u = Unit("artikel", a.group(1), s, section=section) if a else Unit("bijlage", s.lower(), s)
            lid, want_heading = "", True
            continue
        if h and len(s) < 160:
            section = s
            units.append(u)
            u = Unit("tekst", "tekst", "", section=section)
            u.add(s)
            continue
        if want_heading and u.kind == "artikel" and len(s) < 160 and not re.match(r"^(\d+\.|[a-z]\))\s", s) and s[-1] not in ".;:,":
            u.heading, want_heading = s, False
            continue
        want_heading = False
        m = re.match(r"^(\d{1,2})\.\s+(.*)$", s)
        n = re.match(r"^([a-z]{1,2}|[ivx]+)\)\s+(.*)$", s)
        if m and u.kind == "artikel":
            lid = m.group(1)
            u.add(m.group(2), lid, m.group(1) + ".")
        elif n and u.kind == "artikel":
            u.add(n.group(2), f"{lid}/{n.group(1)}" if lid else n.group(1), n.group(1) + ")", 1)
        else:
            u.add(s, lid)
    units.append(u)
    units = [x for x in units if x.parts or x.heading]
    _number(units)
    return units, None  # plain HTML has no structure to measure against
