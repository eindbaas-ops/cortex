"""Readers for diagrams and schemas drawn in other tools. Each returns the same canonical structure as model_formats.

- draw.io / diagrams.net XML (plain or compressed pages)
- PlantUML: component, class, entity, deployment, state and sequence style diagrams (elements and arrows)
- BPMN 2.0 XML: events, tasks, gateways, data objects, lanes, sequence and message flows
- RDF Turtle: SKOS concept schemes and RDFS/OWL classes with their relations
- JSON Schema: object definitions and the references between them
- OpenAPI in YAML

These are read-only formats: the original file is kept byte for byte and stays the thing you edit in its own tool.
"Editable copy" turns the structure into a model that can be drawn on. What a reader does not understand is an error
with a line number, or is counted in attrs.skipped; it is never dropped in silence.
Input is untrusted: XML with a DOCTYPE or entities is refused, sizes are bounded, and nothing is fetched.
"""
from __future__ import annotations

import base64
import html
import json
import re
import urllib.parse
import zlib
from xml.etree import ElementTree as ET

from . import model_formats as F
from .model_formats import FormatError, empty, normalise

MAX_INFLATED = 5_000_000


def _xml(text: str) -> ET.Element:
    if re.search(r"<!\s*(DOCTYPE|ENTITY)", text, re.I):
        raise FormatError("XML with a DOCTYPE or entities is not accepted.", 1)
    try:
        return ET.fromstring(text.lstrip("\ufeff").strip())
    except ET.ParseError as e:
        raise FormatError(f"Not valid XML: {e}", e.position[0] if e.position else None)


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def _plain(s: str) -> str:
    """The text of an HTML label."""
    s = re.sub(r"<\s*(br|/div|/p)[^>]*>", " ", s or "", flags=re.I)
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", "", s))).strip()


# ---------------------------------------------------------------- draw.io

def _drawio_model(diagram: ET.Element) -> ET.Element:
    inner = diagram.find("mxGraphModel")
    if inner is not None:
        return inner
    raw = (diagram.text or "").strip()
    if not raw:
        raise FormatError("A draw.io page is empty.")
    try:
        d = zlib.decompressobj(-15)
        xml = d.decompress(base64.b64decode(raw), MAX_INFLATED)
        if d.unconsumed_tail:
            raise FormatError("A draw.io page is larger than 5 MB.")
        return _xml(urllib.parse.unquote(xml.decode("utf-8")))
    except (ValueError, zlib.error) as e:
        raise FormatError(f"Could not read a compressed draw.io page: {e}")


def _drawio_kind(style: str) -> str:
    s = style.lower()
    if "rhombus" in s or "decision" in s:
        return "decision"
    if "cylinder" in s or "datastore" in s or "database" in s:
        return "data"
    if "shape=table" in s:
        return "entity"
    if "umlactor" in s or "actor" in s:
        return "terminal"
    if "ellipse" in s:
        return "event"
    if "terminator" in s or "arcsize=50" in s:
        return "terminal"
    if "parallelogram" in s:
        return "io"
    if "hexagon" in s:
        return "preparation"
    return "process"


def parse_drawio(text: str) -> dict:
    root = _xml(text)
    if root.tag == "mxGraphModel":
        pages = [("", root)]
    elif root.tag == "mxfile":
        pages = [(d.get("name") or f"Page {i}", _drawio_model(d)) for i, d in enumerate(root.findall("diagram"), 1)]
    else:
        raise FormatError("Expected a draw.io file (mxfile or mxGraphModel).", 1)
    st, skipped, layout = empty(), 0, {}
    many = len(pages) > 1
    for pi, (pname, model) in enumerate(pages, 1):
        pre = f"p{pi}_" if many else ""
        if many:
            st["groups"].append({"id": f"page{pi}", "label": pname})
        cells = {}
        for el in model.iter():
            if el.tag == "mxCell":
                cells.setdefault(el.get("id"), (el, el.get("value") or ""))
            elif el.tag in ("object", "UserObject"):
                c = el.find("mxCell")
                if c is not None:
                    c.set("id", el.get("id") or "")
                    cells[el.get("id")] = (c, el.get("label") or "")
        kids = {}
        for cid, (c, _) in cells.items():
            kids.setdefault(c.get("parent"), []).append(cid)
        nodes, tables, rows_of = set(), {}, {}
        for cid, (c, val) in cells.items():
            if c.get("vertex") != "1":
                continue
            style, parent = c.get("style") or "", c.get("parent")
            pc = cells.get(parent)
            if "edgelabel" in style.lower() or (pc is not None and pc[0].get("edge") == "1"):
                continue  # read with its edge below
            if pc is not None and pc[0].get("vertex") == "1":
                pstyle = (pc[0].get("style") or "").lower()
                if "shape=table" in pstyle or "stacklayout" in pstyle or parent in rows_of:
                    rows_of[cid] = rows_of.get(parent, parent)
                    continue
            label = _plain(val)
            if "swimlane" in style.lower() and "stacklayout" not in style.lower() and "shape=table" not in style.lower():
                st["groups"].append({"id": pre + cid, "label": label or cid})
                continue
            if not label and not kids.get(cid):
                skipped += 1
                continue
            kind = "entity" if "stacklayout" in style.lower() else _drawio_kind(style)
            n = {"id": pre + cid, "kind": kind, "label": label or cid, "attrs": {}}
            if pc is not None and "swimlane" in (pc[0].get("style") or "").lower():
                n["group"] = pre + parent
            elif many:
                n["group"] = f"page{pi}"
            if kind == "entity":
                n["attrs"]["columns"] = []
                tables[cid] = n
            nodes.add(cid)
            st["nodes"].append(n)
            g = c.find("mxGeometry")
            if g is not None and not n.get("group"):
                try:
                    layout[n["id"]] = {"x": float(g.get("x") or 0), "y": float(g.get("y") or 0)}
                except ValueError:
                    pass
        # table and list rows: one column per row, its cells joined
        for cid, owner in rows_of.items():
            if owner in tables and cells[cid][0].get("parent") == owner:
                parts = [_plain(cells[cid][1])] + [_plain(cells[k][1]) for k in kids.get(cid, []) if k in rows_of]
                parts = [p for p in parts if p]
                if parts:
                    pk = "PK" in parts
                    names = [p for p in parts if p not in ("PK", "FK")] or parts
                    m = re.match(r"^[+\-#]?\s*([\w ]+?)\s*[:\s]\s*([\w()\[\], ]+)$", names[0]) if len(names) == 1 else None
                    tables[owner]["attrs"]["columns"].append(
                        {"name": m.group(1) if m else names[0], "type": m.group(2) if m else (names[1] if len(names) > 1 else ""),
                         "pk": pk, "fk": "FK" in parts, "nullable": not pk})
        for cid, (c, val) in cells.items():
            if c.get("edge") != "1":
                continue
            s, t = c.get("source"), c.get("target")
            s, t = rows_of.get(s, s), rows_of.get(t, t)
            if s not in nodes or t not in nodes:
                skipped += 1
                continue
            label = _plain(val) or " ".join(filter(None, (_plain(cells[k][1]) for k in kids.get(cid, []))))
            st["edges"].append({"id": pre + cid, "source": pre + s, "target": pre + t, "kind": "flow", "label": label,
                                "attrs": {"style": "dotted" if "dashed=1" in (c.get("style") or "") else "solid"}})
    if not st["nodes"]:
        raise FormatError("No labelled shapes found in this draw.io file.")
    out = normalise(st)
    out["attrs"] = {"direction": "TD", "skipped": skipped,
                    **({"skipped_note": "unlabelled shapes and arrows with a loose end"} if skipped else {}),
                    **({"layout": layout} if layout and not many and len(layout) == len(out["nodes"]) else {})}
    return out


# ---------------------------------------------------------------- PlantUML

PUML_KIND = {"component": "process", "rectangle": "process", "node": "process", "agent": "process", "artifact": "process",
             "card": "process", "file": "process", "interface": "event", "usecase": "process", "boundary": "process",
             "control": "process", "participant": "process", "queue": "data", "database": "data", "storage": "data",
             "collections": "data", "cloud": "process", "actor": "terminal", "person": "terminal", "state": "process",
             "class": "entity", "abstract class": "entity", "entity": "entity", "enum": "entity", "object": "entity", "map": "entity"}
PUML_GROUP = {"package", "folder", "frame", "cloud", "node", "rectangle", "namespace", "together", "database", "component", "state", "box"}
_KW = "|".join(sorted((k.replace(" ", r"\s+") for k in PUML_KIND), key=len, reverse=True))
_REF = r"(\(\)\s*\"[^\"]+\"|\"[^\"]+\"|\[[^\]]+\]|:[^:]+:|\([^)]+\)|\[\*\]|[\w.$]+)"
_PUML_ARROW = re.compile(r"^" + _REF + r"\s*(?:\"([^\"]*)\")?\s*([<|*o#x}{+^\\/]{0,3}[-.]+(?:\[[^\]]*\])?(?:left|right|up|down|[lrud])?[-.]*[>|*o#x{}+^\\/]{0,3})\s*(?:\"([^\"]*)\")?\s*"
                         + _REF + r"\s*(?::\s*(.*))?$")
_PUML_SKIP = re.compile(r"^(skinparam|hide|show|scale|title|caption|header|footer|legend|left to right|top to bottom|!theme|!pragma|"
                        r"autonumber|activate|deactivate|return|footbox|allow_mixing|set )", re.I)


def _puml_ref(tok: str) -> tuple[str, str, str | None]:
    t = tok.strip()
    if t == "[*]":
        return "start_end", "Start / end", "terminal"
    kind = None
    if t.startswith("()"):
        t, kind = t[2:].strip(), "event"
    elif t.startswith("["):
        kind = "process"
    elif t.startswith(":"):
        kind = "terminal"
    elif t.startswith("("):
        kind = "process"
    label = t.strip('"[]():').strip()
    return F._slug(label), label, kind


def parse_plantuml(text: str) -> dict:
    lines = text.splitlines()
    if not any(l.strip().lower().startswith("@startuml") for l in lines):
        raise FormatError("Expected '@startuml'.", 1)
    st, nodes, alias, stack = empty(), {}, {}, []
    skip_until, body, direction = None, None, "TD"

    def ensure(nid, label=None, kind=None):
        nid = alias.get(nid, nid)
        n = nodes.get(nid)
        if not n:
            n = nodes[nid] = {"id": nid, "kind": kind or "process", "label": label or nid, "attrs": {}}
            g = next((x for x in reversed(stack) if x), None)
            if g:
                n["group"] = g
        elif kind and n.get("_implied"):
            n["kind"] = kind
        return n
    for i, raw in enumerate(lines, 1):
        l = raw.strip()
        if not l or l.startswith("'") or l.lower().startswith(("@startuml", "@enduml")):
            continue
        if skip_until:
            if re.match(skip_until, l, re.I):
                skip_until = None
            continue
        if l.startswith("/'"):
            skip_until = None if "'/" in l else r".*'/"
            continue
        if body is not None:  # members of a class or entity
            if l == "}":
                body = None
                continue
            if re.fullmatch(r"(--|\.\.|==|__).*", l) or "(" in l and ")" in l and not re.search(r":\s*\w+\(", l):
                continue
            m = re.match(r"^([*+\-#~]\s*)?(?:\{\w+\}\s*)?([\w ]+?)\s*(?::\s*(.+))?$", l)
            if m:
                typ = (m.group(3) or "").strip()
                pk = (m.group(1) or "").strip() == "*" or "<<PK>>" in typ
                nodes[body]["attrs"]["columns"].append({"name": m.group(2).strip(), "type": re.sub(r"<<.*?>>", "", typ).strip(), "pk": pk,
                                                        "fk": "<<FK>>" in typ, "nullable": not pk})
            continue
        if l.lower().startswith("left to right"):
            direction = "LR"
            continue
        if re.match(r"^skinparam\b.*\{$", l, re.I):
            skip_until = r"^\}$"
            continue
        if _PUML_SKIP.match(l):
            if re.match(r"^legend\b", l, re.I):
                skip_until = r"^end\s*legend"
            continue
        if re.match(r"^!include", l, re.I):
            raise FormatError("!include is not followed: paste the included text into the file.", i)
        if re.match(r"^note\b", l, re.I):
            if ":" not in l and not re.search(r'"\s*as\s+\w+$', l):
                skip_until = r"^end\s*note"
            continue
        if re.match(r"^(start|stop|end|:.*[;|<>/\]}]|if\s*\(.*\)|while\s*\(|repeat\b|fork\b|partition\b)", l, re.I) and not _PUML_ARROW.match(l):
            raise FormatError("PlantUML activity diagrams are not supported. Draw the flow as a Mermaid flowchart, or use arrows between named steps.", i)
        if l == "}" or re.match(r"^end box$", l, re.I):
            if not stack:
                raise FormatError("'}' without an open block.", i)
            stack.pop()
            continue
        m = re.match(r"^(" + _KW + r"|package|folder|frame|namespace|together|box)\b\s*(.*)$", l, re.I)
        if m:
            kw, rest = re.sub(r"\s+", " ", m.group(1).lower()), m.group(2).strip()
            opens = rest.endswith("{")
            rest = re.sub(r"\s*\{$", "", rest)
            rest = re.sub(r"\s*(<<[^>]*>>|#[\w/|\\-]+)", "", rest).strip()
            nm = re.match(r'^("[^"]+"|\[[^\]]+\]|:[^:]+:|\([^)]+\)|[\w.$]+)?(?:\s+as\s+("[^"]+"|[\w.$]+))?(.*)$', rest)
            a, b, tail = (nm.group(1) or "", nm.group(2) or "", (nm.group(3) or "").strip()) if nm else ("", "", rest)
            if tail and not re.match(r"^(extends|implements|:)", tail):
                raise FormatError(f"Cannot read line: {l}", i)
            quoted_b = b.startswith('"')
            label = (b if quoted_b else a).strip('"[]():') or kw
            nid = F._slug((a if quoted_b or not b else b).strip('"[]():') or f"{kw}_{i}")
            alias[F._slug(label)] = nid
            if opens and PUML_KIND.get(kw) != "entity":
                if kw not in PUML_GROUP:
                    raise FormatError(f"'{kw}' cannot hold other elements here.", i)
                st["groups"].append({"id": nid, "label": label})
                stack.append(nid)
                continue
            if kw not in PUML_KIND:
                continue
            n = ensure(nid, label, PUML_KIND[kw])
            n["kind"], n["label"] = PUML_KIND[kw], label
            n.pop("_implied", None)
            if n["kind"] == "entity":
                n["attrs"].setdefault("columns", [])
                if opens:
                    body = n["id"]
            em = re.match(r"^(extends|implements)\s+([\w.$]+)", tail)
            if em:
                p = ensure(F._slug(em.group(2)), em.group(2), "entity")
                st["edges"].append({"source": n["id"], "target": p["id"], "kind": em.group(1), "label": em.group(1), "attrs": {}})
            continue
        m = _PUML_ARROW.match(l)
        if m:
            left, lcard, arrow, rcard, right, label = m.groups()
            ends = []
            for tok in (left, right):
                nid, lab, kind = _puml_ref(tok)
                known = alias.get(nid, nid) in nodes
                n = ensure(nid, lab, kind)
                if not known and not kind:
                    n["_implied"] = True
                ends.append(n["id"])
            back = bool(re.match(r"^(<|<\||\*|o|\})", arrow)) and not arrow.rstrip().endswith((">", "|>"))
            s, t = (ends[1], ends[0]) if back and arrow.startswith("<") else (ends[0], ends[1])
            kind = "extends" if "|>" in arrow or "<|" in arrow else ("contains" if arrow[0] in "*o" or arrow[-1] in "*o" else "flow")
            card = " ".join(x for x in (lcard, "to" if lcard and rcard else "", rcard) if x)
            st["edges"].append({"source": s, "target": t, "kind": kind, "label": (label or "").strip() or card or ("" if kind == "flow" else kind),
                                "attrs": {"style": "dotted" if "." in arrow else "solid", **({"cardinality": card} if card else {})}})
            continue
        m = re.match(r"^(\[[^\]]+\]|:[^:]+:|\([^)]+\)|\(\)\s*\"?[^\"]+\"?)(?:\s+as\s+([\w.$]+))?$", l)
        if m:
            nid, lab, kind = _puml_ref(m.group(1))
            if m.group(2):
                alias[nid], nid = F._slug(m.group(2)), F._slug(m.group(2))
            n = ensure(nid, lab, kind)
            n["label"] = lab
            continue
        raise FormatError(f"Cannot read line: {l}", i)
    if stack or body:
        raise FormatError("A block is not closed with '}'.", len(lines))
    for n in nodes.values():
        n.pop("_implied", None)
    if not nodes:
        raise FormatError("No elements found in this PlantUML file.")
    st["nodes"] = list(nodes.values())
    out = normalise(st)
    out["attrs"] = {"direction": direction}
    return out


# ---------------------------------------------------------------- BPMN 2.0

def _bpmn_kind(tag: str) -> str | None:
    t = tag.lower()
    if t.endswith("gateway"):
        return "decision"
    if t in ("startevent", "endevent"):
        return "terminal"
    if t.endswith("event"):
        return "event"
    if t.endswith("task") or t in ("callactivity", "subprocess", "transaction", "adhocsubprocess"):
        return "process"
    if t in ("dataobjectreference", "datastorereference"):
        return "data"
    return None


def parse_bpmn(text: str) -> dict:
    root = _xml(text)
    if _local(root.tag) != "definitions":
        raise FormatError("Expected a BPMN 2.0 file (definitions).", 1)
    st, seen, lane_of, layout = empty(), set(), {}, {}
    pools = {p.get("processRef"): p.get("name") for p in root.iter() if _local(p.tag) == "participant"}
    procs = [p for p in root if _local(p.tag) == "process"]
    for p in procs:
        for lane in (x for x in p.iter() if _local(x.tag) == "lane"):
            st["groups"].append({"id": lane.get("id"), "label": lane.get("name") or lane.get("id")})
            for r in lane:
                if _local(r.tag) == "flowNodeRef":
                    lane_of[(r.text or "").strip()] = lane.get("id")
        if len(procs) > 1 and not any(_local(x.tag) == "lane" for x in p.iter()):
            st["groups"].append({"id": p.get("id"), "label": pools.get(p.get("id")) or p.get("name") or p.get("id")})
    for p in procs:
        for el in p.iter():
            kind, eid = _bpmn_kind(_local(el.tag)), el.get("id")
            if not kind or not eid or eid in seen:
                continue
            seen.add(eid)
            tag = _local(el.tag)
            docs = next((c.text for c in el if _local(c.tag) == "documentation" and c.text), "")
            fallback = {"startEvent": "Start", "endEvent": "End"}.get(tag, re.sub(r"(?<!^)([A-Z])", r" \1", tag).capitalize())
            grp = lane_of.get(eid) or (p.get("id") if any(g["id"] == p.get("id") for g in st["groups"]) else None)
            st["nodes"].append({"id": eid, "kind": kind, "label": _plain(el.get("name") or "") or fallback,
                                "attrs": {"bpmn": tag, **({"description": docs.strip()} if docs else {})}, **({"group": grp} if grp else {})})
    skipped = 0
    for el in root.iter():
        tag = _local(el.tag)
        if tag in ("sequenceFlow", "messageFlow"):
            s, t = el.get("sourceRef"), el.get("targetRef")
            if s in seen and t in seen:
                st["edges"].append({"id": el.get("id"), "source": s, "target": t, "kind": "flow", "label": _plain(el.get("name") or ""),
                                    "attrs": {"style": "dotted" if tag == "messageFlow" else "solid"}})
            else:
                skipped += 1
        elif tag == "BPMNShape":
            b = next((c for c in el if _local(c.tag) == "Bounds"), None)
            if b is not None and el.get("bpmnElement") in seen:
                layout[el.get("bpmnElement")] = {"x": float(b.get("x") or 0) * 1.6, "y": float(b.get("y") or 0) * 1.3}
    if not st["nodes"]:
        raise FormatError("No tasks, events or gateways found in this BPMN file.")
    out = normalise(st)
    out["attrs"] = {"direction": "LR", "skipped": skipped, **({"layout": layout} if len(layout) == len(out["nodes"]) else {})}
    return out


# ---------------------------------------------------------------- RDF: SKOS and RDFS/OWL

def _need(module: str, why: str):
    try:
        return __import__(module)
    except ImportError:
        raise FormatError(f"Reading {why} needs the '{module}' package. Run scripts/explorer setup.")


def parse_turtle(text: str) -> dict:
    _need("rdflib", "Turtle")
    from rdflib import BNode, Graph, Literal, URIRef
    from rdflib.namespace import OWL, RDF, RDFS, SKOS
    g = Graph()
    try:
        g.parse(data=text, format="turtle")
    except Exception as e:  # rdflib raises several parser errors
        ln = getattr(e, "lines", None)
        raise FormatError(f"Not valid Turtle: {str(e).splitlines()[0][:200]}", (ln + 1) if isinstance(ln, int) else None)
    ids: dict = {}

    def nid(u):
        if u not in ids:
            base = F._slug(re.split(r"[#/]", str(u).rstrip("/#"))[-1]) if isinstance(u, URIRef) else f"blank{len(ids) + 1}"
            cand, k = base, 2
            while cand in ids.values():
                cand, k = f"{base}_{k}", k + 1
            ids[u] = cand
        return ids[u]

    def lab(u, props):
        for p in props:
            vals = sorted((v for v in g.objects(u, p) if isinstance(v, Literal)), key=lambda v: (v.language != "en", v.language or "", str(v)))
            if vals:
                return str(vals[0])
        return nid(u)

    def by_lang(u, p, lang):
        return sorted(str(v) for v in g.objects(u, p) if isinstance(v, Literal) and (v.language or "en").split("-")[0] == lang)
    st, kinds = empty(), {}
    concepts = set(g.subjects(RDF.type, SKOS.Concept)) | set(g.subjects(SKOS.broader)) | set(g.objects(None, SKOS.broader))
    for c in sorted(concepts, key=str):
        kinds[c] = "concept"
        a = {"uri": str(c)}
        for lang in ("en", "nl"):
            pref = by_lang(c, SKOS.prefLabel, lang)
            if pref:
                a[f"pref_{lang}"] = pref[0]
            a[f"alt_{lang}"] = by_lang(c, SKOS.altLabel, lang)
        d = by_lang(c, SKOS.definition, "en") or by_lang(c, SKOS.definition, "nl")
        a["definition"] = d[0] if d else ""
        st["nodes"].append({"id": nid(c), "kind": "concept", "label": lab(c, [SKOS.prefLabel, RDFS.label]), "attrs": a})
    classes = {c for t in (OWL.Class, RDFS.Class) for c in g.subjects(RDF.type, t)} | set(g.subjects(RDFS.subClassOf)) | set(g.objects(None, RDFS.subClassOf))
    classes = {c for c in classes if not isinstance(c, BNode) and c not in kinds}
    dprops = [p for p in g.subjects(RDF.type, OWL.DatatypeProperty) if isinstance(p, URIRef)]
    for c in sorted(classes, key=str):
        kinds[c] = "class"
        a = {"uri": str(c)}
        note = next(iter(sorted(str(v) for v in g.objects(c, RDFS.comment))), "")
        if note:
            a["definition"] = note
        cols = [{"name": lab(p, [RDFS.label]), "type": nid(next(iter(sorted(g.objects(p, RDFS.range), key=str)), URIRef("urn:x/text"))), "nullable": True}
                for p in sorted(dprops, key=str) if (p, RDFS.domain, c) in g]
        if cols:
            a["columns"] = cols
        st["nodes"].append({"id": nid(c), "kind": "class", "label": lab(c, [RDFS.label, SKOS.prefLabel]), "attrs": a})
    for s in sorted({s for s, _, o in g.triples((None, RDF.type, None)) if o in classes and isinstance(s, URIRef) and s not in kinds}, key=str):
        kinds[s] = "individual"
        st["nodes"].append({"id": nid(s), "kind": "individual", "label": lab(s, [RDFS.label, SKOS.prefLabel]), "attrs": {"uri": str(s)}})
    fixed = {SKOS.broader: ("broader", "broader"), SKOS.related: ("related", "related"), RDFS.subClassOf: ("subclass_of", "is a kind of"),
             RDF.type: ("instance_of", "is a")}
    oprops = {p for p in g.subjects(RDF.type, OWL.ObjectProperty)}
    for s, p, o in sorted(g, key=lambda t: tuple(map(str, t))):
        if s in kinds and o in kinds:
            k, l = fixed.get(p) or ("relation", lab(p, [RDFS.label]))
            st["edges"].append({"source": nid(s), "target": nid(o), "kind": k, "label": l, "attrs": {}})
    for p in sorted(oprops, key=str):
        for d in g.objects(p, RDFS.domain):
            for r in g.objects(p, RDFS.range):
                if d in kinds and r in kinds:
                    st["edges"].append({"source": nid(d), "target": nid(r), "kind": "relation", "label": lab(p, [RDFS.label]), "attrs": {"property": nid(p)}})
    # narrower is the inverse of broader; add it only where broader is not already stated
    for s, o in g.subject_objects(SKOS.narrower):
        if s in kinds and o in kinds and (o, SKOS.broader, s) not in g:
            st["edges"].append({"source": nid(o), "target": nid(s), "kind": "broader", "label": "broader", "attrs": {}})
    if not st["nodes"]:
        raise FormatError("No SKOS concepts or RDFS/OWL classes found in this Turtle file.")
    return normalise(st)


def to_owl(st: dict, base: str = "https://example.invalid/model/") -> str:
    """Ontology as RDFS/OWL Turtle: types become classes, elements individuals, relationships object properties."""
    esc, sl = F._ttl, F._slug
    out = ["@prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> .", "@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .",
           "@prefix owl: <http://www.w3.org/2002/07/owl#> .", f"@prefix m: <{base}> .", ""]
    nodes = {n["id"]: n for n in st["nodes"]}
    is_class = {i for i, n in nodes.items() if n["kind"] in ("class", "concept")}
    for k in sorted({n["kind"] for n in st["nodes"] if n["id"] not in is_class and n["kind"] != "individual"}):
        out.append(f'm:type_{sl(k)} a owl:Class ; rdfs:label "{esc(k.replace("_", " "))}"@en .')
    props = {}
    for e in st["edges"]:
        if e["kind"] in ("subclass_of", "broader", "instance_of", "classified_as"):
            continue
        props.setdefault("rel_" + sl((e["label"] or e["kind"]).lower()), e["label"] or e["kind"])
    for p, l in sorted(props.items()):
        out.append(f'm:{p} a owl:ObjectProperty ; rdfs:label "{esc(l)}"@en .')
    out.append("")
    for i in sorted(nodes):
        n = nodes[i]
        typ = "owl:Class" if i in is_class else (f"m:type_{sl(n['kind'])}" if n["kind"] != "individual" else "owl:NamedIndividual")
        lines = [f"m:{sl(i)} a {typ}", f'  rdfs:label "{esc(n["label"])}"@en']
        if n["attrs"].get("definition"):
            lines.append(f'  rdfs:comment "{esc(n["attrs"]["definition"])}"@en')
        after = []
        for e in sorted((e for e in st["edges"] if e["source"] == i), key=lambda e: (e["kind"], e["target"])):
            t = f"m:{sl(e['target'])}"
            if e["kind"] in ("subclass_of", "broader"):
                lines.append(f"  rdfs:subClassOf {t}")
            elif e["kind"] in ("instance_of", "classified_as"):
                lines.append(f"  rdf:type {t}")
            elif i in is_class and e["target"] in is_class:
                after.append(f"m:rel_{sl((e['label'] or e['kind']).lower())} rdfs:domain m:{sl(i)} ; rdfs:range {t} .")
            else:
                lines.append(f"  m:rel_{sl((e['label'] or e['kind']).lower())} {t}")
        out.append(" ;\n".join(lines) + " .")
        out += after
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------- JSON Schema and OpenAPI YAML

def _type_of(v) -> tuple[str, str | None]:
    """(readable type, name of a referenced definition)."""
    if not isinstance(v, dict):
        return "any", None
    if isinstance(v.get("$ref"), str):
        n = v["$ref"].rstrip("/").split("/")[-1]
        return n, n
    if "enum" in v:
        return "enum", None
    for k in ("anyOf", "oneOf", "allOf"):
        if isinstance(v.get(k), list):
            found = [_type_of(x) for x in v[k]]
            return " | ".join(dict.fromkeys(f[0] for f in found)), next((f[1] for f in found if f[1]), None)
    t = v.get("type")
    if t == "array":
        inner, ref = _type_of(v.get("items") or {})
        return f"{inner}[]", ref
    return " | ".join(t) if isinstance(t, list) else str(t or v.get("const") or "any"), None


def parse_json_schema(text: str) -> dict:
    try:
        doc = json.loads(text)
    except json.JSONDecodeError as e:
        raise FormatError(f"Not valid JSON: {e.msg}", e.lineno)
    defs = {**(doc.get("definitions") or {}), **(doc.get("$defs") or {})} if isinstance(doc, dict) else {}
    if not isinstance(doc, dict) or not ("$schema" in doc or "properties" in doc or defs):
        raise FormatError("Expected a JSON Schema with '$schema', 'properties' or '$defs'.")
    st, todo, done = empty(), [], set()
    if doc.get("properties") or not defs:
        todo.append((str(doc.get("title") or "root"), doc))
    todo += list(defs.items())
    while todo:
        name, s = todo.pop(0)
        if name in done or not isinstance(s, dict):
            continue
        done.add(name)
        req, cols = set(s.get("required") or []), []
        for k, v in (s.get("properties") or {}).items():
            typ, ref = _type_of(v)
            nested = v if isinstance(v, dict) and v.get("properties") else (v.get("items") if isinstance(v, dict) and isinstance(v.get("items"), dict) and v["items"].get("properties") else None)
            if nested:
                ref = f"{name}.{k}"
                typ = ref + ("[]" if v.get("type") == "array" else "")
                todo.append((ref, nested))
            cols.append({"name": k, "type": typ, "nullable": k not in req})
            if ref:
                st["edges"].append({"source": name, "target": ref, "kind": "contains", "label": k, "attrs": {}})
        st["nodes"].append({"id": name, "kind": "schema", "label": name,
                            "attrs": {"columns": cols, **({"definition": s["description"]} if isinstance(s.get("description"), str) else {})}})
    st["edges"] = [e for e in st["edges"] if e["target"] in done]
    out = normalise(st)
    out["attrs"] = {"title": str(doc.get("title") or ""), "id": str(doc.get("$id") or "")}
    return out


def parse_openapi_yaml(text: str) -> dict:
    yaml = _need("yaml", "OpenAPI in YAML")
    if len(re.findall(r"(?m)(^|[\s\[,])\*\w", text)) > 200:
        raise FormatError("Too many YAML aliases.")
    try:
        doc = yaml.safe_load(text)
    except yaml.YAMLError as e:
        mark = getattr(e, "problem_mark", None)
        raise FormatError(f"Not valid YAML: {getattr(e, 'problem', None) or e}", mark.line + 1 if mark else None)
    return F.parse_openapi(json.dumps(doc, default=str))


F.PARSERS.update({"drawio": parse_drawio, "plantuml": parse_plantuml, "bpmn_xml": parse_bpmn, "rdf_turtle": parse_turtle,
                  "json_schema": parse_json_schema, "openapi_yaml": parse_openapi_yaml})


def detect(filename: str, text: str) -> str:
    """Recognise a file by its content first, then its name."""
    f, t = (filename or "").lower(), text.lstrip("\ufeff \t\r\n")
    head = t[:6000]
    if t.startswith("<"):
        if re.search(r"<(mxfile|mxGraphModel)\b", head):
            return "drawio"
        if re.search(r"<(\w+:)?definitions\b", head) and "bpmn" in head.lower():
            return "bpmn_xml"
        raise FormatError("Unrecognised XML. Supported: draw.io and BPMN 2.0.")
    if "@startuml" in head.lower():
        return "plantuml"
    if f.endswith((".ttl", ".turtle")) or re.search(r"^\s*(@prefix|PREFIX)\s", head, re.M):
        return "rdf_turtle"
    if t.startswith("{"):
        try:
            d = json.loads(t)
        except json.JSONDecodeError:
            return F.detect(filename, text)
        if isinstance(d, dict) and "nodes" not in d and "openapi" not in d and "swagger" not in d and (
                "$schema" in d or "$defs" in d or (d.get("type") == "object" and "properties" in d)):
            return "json_schema"
        return F.detect(filename, text)
    if f.endswith((".yaml", ".yml")) or re.search(r"^(openapi|swagger)\s*:", head, re.M):
        if re.search(r"^['\"]?(openapi|swagger)['\"]?\s*:", t, re.M):
            return "openapi_yaml"
        raise FormatError("Unrecognised YAML. Only OpenAPI documents are read from YAML.")
    return F.detect(filename, text)
