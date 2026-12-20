"""Model formats: parse source files into one canonical structure and generate perspectives from it.

Canonical structure (explorer.structure/v1):
  {"nodes": [{"id", "kind", "label", "attrs": {...}, "group": optional}],
   "edges": [{"id", "source", "target", "kind", "label", "attrs": {...}}],
   "groups": [{"id", "label"}]}

Parsers raise FormatError with a line number. Generators are deterministic (sorted, stable IDs).
"""
from __future__ import annotations

import json
import re


class FormatError(ValueError):
    def __init__(self, message: str, line: int | None = None):
        super().__init__(message)
        self.line = line


def empty() -> dict:
    return {"nodes": [], "edges": [], "groups": []}


def _slug(s: str) -> str:
    return re.sub(r"[^A-Za-z0-9_]", "_", s).strip("_") or "n"


def normalise(st: dict) -> dict:
    """Validate shape, drop dangling edges, sort for deterministic output."""
    if not isinstance(st, dict):
        raise FormatError("Structure must be an object with nodes and edges.")
    nodes, seen = [], set()
    for n in st.get("nodes") or []:
        if not isinstance(n, dict) or not str(n.get("id", "")).strip():  # noqa: E501
            raise FormatError("Every node needs an id.")
        nid = str(n["id"]).strip()
        if nid in seen:
            raise FormatError(f"Duplicate node id '{nid}'.")
        seen.add(nid)
        nodes.append({"id": nid, "kind": str(n.get("kind") or "node"), "label": str(n.get("label") or nid),
                      "attrs": n.get("attrs") if isinstance(n.get("attrs"), dict) else {},
                      **({"group": str(n["group"])} if n.get("group") else {})})
    edges, eids = [], set()
    for i, e in enumerate(st.get("edges") or []):
        if not isinstance(e, dict):
            raise FormatError(f"Edge {i + 1} must be an object.")
        s, t = str(e.get("source", e.get("from", ""))), str(e.get("target", e.get("to", "")))
        if s not in seen or t not in seen:
            raise FormatError(f"Edge {e.get('id') or i + 1} points at an unknown node ({s} → {t}).")
        eid = str(e.get("id") or f"e{i + 1}")
        while eid in eids:
            eid += "_"
        eids.add(eid)
        edges.append({"id": eid, "source": s, "target": t, "kind": str(e.get("kind") or "edge"),
                      "label": str(e.get("label") or ""), "attrs": e.get("attrs") if isinstance(e.get("attrs"), dict) else {}})
    groups = [{"id": str(g["id"]), "label": str(g.get("label") or g["id"])} for g in st.get("groups") or []
              if isinstance(g, dict) and g.get("id")]
    return {"nodes": nodes, "edges": edges, "groups": groups}


# ---------------------------------------------------------------- PostgreSQL DDL

TYPE_RE = r"[a-zA-Z_][a-zA-Z0-9_ ]*(?:\([0-9, ]+\))?(?:\[\])?"


def _split_top(s: str) -> list[str]:
    out, depth, cur = [], 0, []
    for ch in s:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth == 0:
            out.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    if "".join(cur).strip():
        out.append("".join(cur).strip())
    return out


def _ident(s: str) -> str:
    s = s.strip().strip('"')
    return s.split(".")[-1].strip('"')


def parse_sql(text: str) -> dict:
    src = re.sub(r"--[^\n]*", "", text)
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    st = empty()
    tables = {}
    fks = []
    for m in re.finditer(r"create\s+table\s+(?:if\s+not\s+exists\s+)?([\w\".]+)\s*\((.*?)\)\s*;", src, re.I | re.S):
        full = m.group(1).replace('"', "")
        schema = full.split(".")[0] if "." in full else "public"
        name = _ident(m.group(1))
        cols, pk = [], []
        for part in _split_top(m.group(2)):
            low = part.lower()
            if low.startswith(("primary key",)):
                pk += [_ident(c) for c in re.findall(r"\((.*?)\)", part)[0].split(",")]
                continue
            if low.startswith(("constraint", "foreign key", "unique", "check", "exclude")):
                fk = re.search(r"foreign\s+key\s*\((.*?)\)\s*references\s+([\w\".]+)\s*\((.*?)\)", part, re.I)
                if fk:
                    fks.append((name, [_ident(c) for c in fk.group(1).split(",")], _ident(fk.group(2)), [_ident(c) for c in fk.group(3).split(",")]))
                pkm = re.search(r"primary\s+key\s*\((.*?)\)", part, re.I)
                if pkm:
                    pk += [_ident(c) for c in pkm.group(1).split(",")]
                continue
            cm = re.match(r'("?[\w]+"?)\s+(.+)$', part, re.S)
            if not cm:
                continue
            cname = _ident(cm.group(1))
            rest = cm.group(2).strip()
            tm = re.match(r"(" + TYPE_RE + r")", rest)
            ctype = tm.group(1).strip() if tm else rest.split()[0]
            for kw in (" not", " null", " primary", " references", " default", " unique", " check", " generated", " constraint", " collate"):
                i = ctype.lower().find(kw)
                if i > 0:
                    ctype = ctype[:i]
            ctype = ctype.strip()
            rl = rest.lower()
            col = {"name": cname, "type": ctype, "nullable": " not null" not in " " + rl and "primary key" not in rl,
                   "pk": "primary key" in rl, "unique": " unique" in " " + rl}
            ref = re.search(r"references\s+([\w\".]+)\s*(?:\((.*?)\))?", rest, re.I)
            if ref:
                fks.append((name, [cname], _ident(ref.group(1)), [_ident(ref.group(2) or "id")]))
            cols.append(col)
        for c in cols:
            if c["name"] in pk:
                c["pk"], c["nullable"] = True, False
        tables[name] = True
        st["nodes"].append({"id": name, "kind": "entity", "label": name, "attrs": {"schema": schema, "columns": cols}})
    for m in re.finditer(r"alter\s+table\s+(?:only\s+)?([\w\".]+)\s+add\s+(?:constraint\s+[\w\"]+\s+)?foreign\s+key\s*\((.*?)\)\s*"
                         r"references\s+([\w\".]+)\s*\((.*?)\)", src, re.I | re.S):
        fks.append((_ident(m.group(1)), [_ident(c) for c in m.group(2).split(",")], _ident(m.group(3)), [_ident(c) for c in m.group(4).split(",")]))
    if not st["nodes"]:
        raise FormatError("No CREATE TABLE statements found.", 1)
    for i, (t, fc, rt, rc) in enumerate(fks, 1):
        if rt not in tables:
            st["nodes"].append({"id": rt, "kind": "entity", "label": rt, "attrs": {"schema": "external", "columns": [], "external": True}})
            tables[rt] = True
        st["edges"].append({"id": f"fk{i}", "source": t, "target": rt, "kind": "fk", "label": ", ".join(fc) + " → " + ", ".join(rc),
                            "attrs": {"from_columns": fc, "to_columns": rc}})
    return normalise(st)


PG_RESERVED = set("""all analyse analyze and any array as asc asymmetric both case cast check collate column constraint create
current_catalog current_date current_role current_time current_timestamp current_user default deferrable desc distinct do
else end except false fetch for foreign from grant group having in initially intersect into lateral leading limit localtime
localtimestamp not null offset on only or order placing primary references returning select session_user some symmetric
table then to trailing true union unique user using variadic when where window with""".split())


def qi(name: str) -> str:
    """Quote a PostgreSQL identifier when it is not a plain lower-case name or is a reserved word."""
    if re.fullmatch(r"[a-z_][a-z0-9_$]*", name) and name not in PG_RESERVED:
        return name
    return '"' + name.replace('"', '""') + '"'


def to_sql(st: dict) -> str:
    out = ["-- Generated by Ontology Explorer from the model structure. Review before running anywhere.", ""]
    ents = {n["id"]: n for n in st["nodes"] if n["kind"] == "entity"}
    fk_by = {}
    for e in st["edges"]:
        if e["kind"] == "fk":
            fk_by.setdefault(e["source"], []).append(e)
    # An ER relationship becomes a foreign key only when the many side has an FK column named after the one side
    # (customer_id → CUSTOMER). Otherwise it is kept as a comment: guessing columns would invent schema.
    notes = []
    for e in st["edges"]:
        if e["kind"] != "relationship":
            continue
        one, many = (e["source"], e["target"]) if e["attrs"].get("left") in ("one", "zero_or_one") else (e["target"], e["source"])
        cols = (ents.get(many) or {}).get("attrs", {}).get("columns") or []
        hit = next((c for c in cols if c.get("fk") and c["name"].lower() in (f"{one.lower()}_id", f"{one.lower()}id")), None)
        if hit:
            fk_by.setdefault(many, []).append({"target": one, "attrs": {"from_columns": [hit["name"]], "to_columns": ["id"]}})
        else:
            notes.append(f"-- relationship {e['source']} {e['label'] or '—'} {e['target']}: no foreign-key column named for it")
    for n in sorted([n for n in ents.values() if not n["attrs"].get("external")], key=lambda n: n["id"]):
        cols = n["attrs"].get("columns") or []
        lines = []
        pks = [c["name"] for c in cols if c.get("pk")]
        for c in cols:
            s = f'  {qi(c["name"])} {c.get("type") or "text"}'
            if not c.get("nullable", True) and not (c.get("pk") and len(pks) == 1):
                s += " not null"
            if c.get("pk") and len(pks) == 1:
                s += " primary key"
            if c.get("unique") and not c.get("pk"):
                s += " unique"
            lines.append(s)
        if len(pks) > 1:
            lines.append(f"  primary key ({', '.join(qi(x) for x in pks)})")
        for e in fk_by.get(n["id"], []):
            fc = e["attrs"].get("from_columns") or []
            tc = e["attrs"].get("to_columns") or ["id"]
            if fc:
                lines.append(f"  foreign key ({', '.join(qi(x) for x in fc)}) references {qi(e['target'])} "
                             f"({', '.join(qi(x) for x in tc)})")
        schema = n["attrs"].get("schema")
        qn = f"{qi(schema)}.{qi(n['id'])}" if schema and schema not in ("public", "external") else qi(n["id"])
        out.append(f"create table {qn} (\n" + ",\n".join(lines) + "\n);\n" if lines else f"create table {qn} ();\n")
    if notes:
        out += notes + [""]
    return "\n".join(out)


# ---------------------------------------------------------------- Mermaid ER

REL = {"||": "one", "|o": "zero_or_one", "o|": "zero_or_one", "}|": "one_or_more", "|{": "one_or_more", "}o": "zero_or_more", "o{": "zero_or_more"}


def parse_mermaid_er(text: str) -> dict:
    lines = text.splitlines()
    if not any(l.strip().lower().startswith("erdiagram") for l in lines):
        raise FormatError("Expected 'erDiagram' on the first line.", 1)
    st = empty()
    ents = {}
    cur = None
    for i, raw in enumerate(lines, 1):
        l = raw.strip()
        if not l or l.lower().startswith("erdiagram") or l.startswith("%%"):
            continue
        if cur is not None:
            if l == "}":
                cur = None
                continue
            m = re.match(r'([\w\[\]()<>,]+)\s+([\w]+)(?:\s+(PK|FK|UK)(?:\s*,\s*(PK|FK|UK))*)?(?:\s+"(.*)")?$', l)
            if not m:
                raise FormatError(f"Cannot read attribute line: {l}", i)
            keys = re.findall(r"\b(PK|FK|UK)\b", l)
            ents[cur]["attrs"]["columns"].append({"name": m.group(2), "type": m.group(1), "pk": "PK" in keys,
                                                  "fk": "FK" in keys, "unique": "UK" in keys, "nullable": "PK" not in keys,
                                                  **({"comment": m.group(5)} if m.group(5) else {})})
            continue
        m = re.match(r'([\w-]+)\s*\{$', l)
        if m:
            cur = m.group(1)
            ents.setdefault(cur, {"id": cur, "kind": "entity", "label": cur, "attrs": {"columns": []}})
            continue
        m = re.match(r'([\w-]+)\s+([|}o]{2})(--|\.\.)([|{o]{2})\s+([\w-]+)\s*:\s*(.+)$', l)
        if m:
            a, la, line_, rb, b, label = m.groups()
            for x in (a, b):
                ents.setdefault(x, {"id": x, "kind": "entity", "label": x, "attrs": {"columns": []}})
            st["edges"].append({"id": f"r{len(st['edges']) + 1}", "source": a, "target": b, "kind": "relationship",
                                "label": label.strip().strip('"'),
                                "attrs": {"left": REL.get(la, la), "right": REL.get(rb, rb), "identifying": line_ == "--"}})
            continue
        m = re.match(r'([\w-]+)$', l)
        if m:
            ents.setdefault(m.group(1), {"id": m.group(1), "kind": "entity", "label": m.group(1), "attrs": {"columns": []}})
            continue
        raise FormatError(f"Cannot read line: {l}", i)
    if cur is not None:
        raise FormatError(f"Entity {cur} is not closed with '}}'.", len(lines))
    st["nodes"] = list(ents.values())
    return normalise(st)


INV = {"one": ("||", "||"), "zero_or_one": ("|o", "o|"), "one_or_more": ("}|", "|{"), "zero_or_more": ("}o", "o{")}


def to_mermaid_er(st: dict) -> str:
    out = ["erDiagram"]
    for n in sorted([n for n in st["nodes"] if n["kind"] == "entity"], key=lambda n: n["id"]):
        cols = n["attrs"].get("columns") or []
        if not cols:
            out.append(f"  {_slug(n['id'])}")
            continue
        out.append(f"  {_slug(n['id'])} {{")
        for c in cols:
            keys = ",".join(k for k, f in (("PK", c.get("pk")), ("FK", c.get("fk")), ("UK", c.get("unique") and not c.get("pk"))) if f)
            t = re.sub(r"[^\w\[\]]", "_", str(c.get("type") or "text"))
            out.append(f"    {t} {_slug(c['name'])}{(' ' + keys) if keys else ''}")
        out.append("  }")
    for e in st["edges"]:
        if e["kind"] == "fk":
            left, right = "}o", "||"
            out.append(f'  {_slug(e["source"])} {left}--{right} {_slug(e["target"])} : "{e["label"] or "references"}"')
        elif e["kind"] == "relationship":
            l = INV.get(e["attrs"].get("left"), ("||", "||"))[0]
            r = INV.get(e["attrs"].get("right"), ("||", "||"))[1]
            dash = "--" if e["attrs"].get("identifying", True) else ".."
            out.append(f'  {_slug(e["source"])} {l}{dash}{r} {_slug(e["target"])} : "{e["label"] or "relates"}"')
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------- Mermaid flowchart (process, decision tree, architecture)

SHAPES = [(r"\(\[(.+?)\]\)", "terminal"), (r"\[\((.+?)\)\]", "data"), (r"\(\((.+?)\)\)", "event"), (r"\{\{(.+?)\}\}", "preparation"),
          (r"\{(.+?)\}", "decision"), (r"\[\/(.+?)\/\]", "io"), (r"\[(.+?)\]", "process"), (r"\((.+?)\)", "process")]
NODE = r"([A-Za-z_][\w-]*)"


def _node_def(tok: str):
    tok = tok.strip()
    m = re.match(NODE + r"(.*)$", tok)
    if not m:
        return None, None, None
    nid, rest = m.group(1), m.group(2).strip()
    if not rest:
        return nid, None, None
    for rx, kind in SHAPES:
        mm = re.fullmatch(rx, rest)
        if mm:
            return nid, mm.group(1).strip().strip('"'), kind
    return nid, None, None


# Longest forms first: an arrow with a |label|, then "-- label -->", then the bare arrows.
EDGE = re.compile(r"\s*((?:-->|==>|-\.->|---|-\.-)\|[^|]*\||--\s+[^\s|>-][^|>]*?\s+-->|==\s+[^=|>]+?\s+==>|-\.->|==>|-->|---|-\.-|~~~)\s*")


def parse_mermaid_flow(text: str) -> dict:
    lines = text.splitlines()
    head = next((l.strip() for l in lines if l.strip() and not l.strip().startswith("%%")), "")
    m = re.match(r"(flowchart|graph)\s*(TD|TB|BT|LR|RL)?", head, re.I)
    if not m:
        raise FormatError("Expected 'flowchart TD' (or graph LR, …) on the first line.", 1)
    st = empty()
    st["attrs"] = {"direction": (m.group(2) or "TD").upper()}
    nodes = {}
    group_stack = []

    def ensure(nid, label=None, kind=None):
        n = nodes.get(nid)
        if not n:
            n = nodes[nid] = {"id": nid, "kind": kind or "process", "label": label or nid, "attrs": {}}
            if group_stack:
                n["group"] = group_stack[-1]
        if label:
            n["label"] = label
        if kind:
            n["kind"] = kind
        return n
    started = False
    for i, raw in enumerate(lines, 1):
        l = raw.strip().rstrip(";")
        if not l or l.startswith("%%"):
            continue
        if not started:
            started = True
            continue
        if l.lower().startswith(("classdef", "class ", "style ", "linkstyle", "click ", "direction ")):
            continue
        sm = re.match(r"subgraph\s+([\w-]+)(?:\s*\[(.+?)\])?\s*$", l, re.I) or re.match(r'subgraph\s+"?(.+?)"?\s*$', l, re.I)
        if sm:
            gid = _slug(sm.group(1))
            label = (sm.group(2) if sm.lastindex and sm.lastindex >= 2 and sm.group(2) else sm.group(1)).strip('"')
            st["groups"].append({"id": gid, "label": label})
            group_stack.append(gid)
            continue
        if l.lower() == "end":
            if not group_stack:
                raise FormatError("'end' without a subgraph.", i)
            group_stack.pop()
            continue
        parts = EDGE.split(l)
        if len(parts) == 1:
            nid, label, kind = _node_def(parts[0])
            if not nid:
                raise FormatError(f"Cannot read line: {l}", i)
            ensure(nid, label, kind)
            continue
        prev = None
        k = 0
        while k < len(parts):
            tok = parts[k]
            if k % 2 == 0:
                nid, label, kind = _node_def(tok)
                if not nid:
                    raise FormatError(f"Cannot read node in: {l}", i)
                ensure(nid, label, kind)
                if prev is not None:
                    arrow = parts[k - 1].strip()
                    lab = ""
                    mm = (re.match(r"(?:-->|==>|-\.->|---|-\.-)\|(.*)\|", arrow) or re.match(r"--\s+(.+?)\s+-->", arrow)
                          or re.match(r"==\s+(.+?)\s+==>", arrow))
                    if mm:
                        lab = mm.group(1).strip()
                    style = "dotted" if "-." in arrow else ("thick" if "==" in arrow else "solid")
                    st["edges"].append({"id": f"e{len(st['edges']) + 1}", "source": prev, "target": nid, "kind": "flow",
                                        "label": lab, "attrs": {"style": style}})
                prev = nid
            k += 1
    if group_stack:
        raise FormatError("A subgraph is not closed with 'end'.", len(lines))
    st["nodes"] = list(nodes.values())
    out = normalise(st)
    out["attrs"] = st["attrs"]
    return out


BRACKETS = {"terminal": ("([", "])"), "data": ("[(", ")]"), "event": ("((", "))"), "decision": ("{", "}"), "preparation": ("{{", "}}"),
            "io": ("[/", "/]"), "process": ("[", "]")}


def _ml(s: str) -> str:
    return '"' + s.replace('"', "'") + '"'


def to_mermaid_flow(st: dict, direction: str | None = None) -> str:
    d = direction or (st.get("attrs") or {}).get("direction") or "TD"
    out = [f"flowchart {d}"]
    groups = {g["id"]: g for g in st.get("groups") or []}
    by_group = {}
    for n in st["nodes"]:
        by_group.setdefault(n.get("group"), []).append(n)

    def node_line(n):
        o, c = BRACKETS.get(n["kind"], ("[", "]"))
        return f"{_slug(n['id'])}{o}{_ml(n['label'])}{c}"
    for n in by_group.get(None, []):
        out.append("  " + node_line(n))
    for gid, ns in by_group.items():
        if gid is None:
            continue
        out.append(f"  subgraph {_slug(gid)} [{_ml(groups.get(gid, {'label': gid})['label'])}]")
        for n in ns:
            out.append("    " + node_line(n))
        out.append("  end")
    for e in st["edges"]:
        arrow = "-.->" if e["attrs"].get("style") == "dotted" else ("==>" if e["attrs"].get("style") == "thick" else "-->")
        lab = f"|{e['label'].replace('|', '/')}|" if e["label"] else ""
        out.append(f"  {_slug(e['source'])} {arrow}{lab} {_slug(e['target'])}")
    return "\n".join(out) + "\n"


# ---------------------------------------------------------------- n8n workflow JSON

def n8n_kind(t: str) -> str:
    t = (t or "").lower()
    if "trigger" in t or "webhook" in t or "cron" in t or "schedule" in t:
        return "trigger"
    if t.endswith(".if") or t.endswith(".switch") or ".filter" in t:
        return "decision"
    if "httprequest" in t:
        return "http"
    if "agent" in t or "langchain" in t or "openai" in t or "ollama" in t:
        return "agent"
    if ".code" in t or ".function" in t:
        return "code"
    if "respondtowebhook" in t:
        return "terminal"
    return "step"


def parse_n8n(text: str) -> dict:
    try:
        wf = json.loads(text)
    except json.JSONDecodeError as e:
        raise FormatError(f"Not valid JSON: {e.msg}", e.lineno)
    if not isinstance(wf, dict) or not isinstance(wf.get("nodes"), list) or not isinstance(wf.get("connections"), dict):
        raise FormatError("An n8n workflow has 'nodes' (list) and 'connections' (object).")
    st = empty()
    names = set()
    for n in wf["nodes"]:
        name = n.get("name")
        if not name:
            raise FormatError("An n8n node has no name.")
        names.add(name)
        params = n.get("parameters") or {}
        summary = {k: params[k] for k in ("path", "httpMethod", "url", "method", "operation", "conditions", "mode") if k in params}
        st["nodes"].append({"id": name, "kind": n8n_kind(n.get("type", "")), "label": name,
                            "attrs": {"type": n.get("type"), "typeVersion": n.get("typeVersion"), "position": n.get("position"),
                                      "parameters_summary": json.loads(json.dumps(summary, default=str)),
                                      "credentials": sorted((n.get("credentials") or {}).keys())}})
    for src, outs in wf["connections"].items():
        for kind, branches in (outs or {}).items():
            for idx, branch in enumerate(branches or []):
                for c in branch or []:
                    if src not in names or c.get("node") not in names:
                        raise FormatError(f"Connection {src} → {c.get('node')} refers to an unknown node.")
                    lab = ""
                    t = next((n.get("type", "") for n in wf["nodes"] if n.get("name") == src), "")
                    if t.endswith(".if"):
                        lab = "true" if idx == 0 else "false"
                    elif len(branches) > 1:
                        lab = f"output {idx}"
                    st["edges"].append({"id": f"c{len(st['edges']) + 1}", "source": src, "target": c["node"], "kind": "flow",
                                        "label": lab, "attrs": {"connection": kind, "output": idx}})
    out = normalise(st)
    out["attrs"] = {"name": wf.get("name", ""), "active": bool(wf.get("active")), "direction": "LR"}
    return out


# ---------------------------------------------------------------- OpenAPI (JSON)

def parse_openapi(text: str) -> dict:
    try:
        doc = json.loads(text)
    except json.JSONDecodeError as e:
        raise FormatError(f"Not valid JSON: {e.msg}", e.lineno)
    if not isinstance(doc, dict) or not ("openapi" in doc or "swagger" in doc) or not isinstance(doc.get("paths"), dict):
        raise FormatError("Expected an OpenAPI document with 'openapi' and 'paths'.")
    st = empty()
    schemas = (doc.get("components") or {}).get("schemas") or doc.get("definitions") or {}
    for name, sch in sorted(schemas.items()):
        props = sch.get("properties") or {}
        req = set(sch.get("required") or [])
        st["nodes"].append({"id": f"schema:{name}", "kind": "schema", "label": name,
                            "attrs": {"columns": [{"name": k, "type": v.get("type") or (v.get("$ref", "").split("/")[-1]) or "object",
                                                   "nullable": k not in req} for k, v in props.items()]}})
    known = {n["id"] for n in st["nodes"]}

    def refs(obj):
        out = []
        if isinstance(obj, dict):
            for k, v in obj.items():
                if k == "$ref" and isinstance(v, str):
                    out.append(v.split("/")[-1])
                else:
                    out += refs(v)
        elif isinstance(obj, list):
            for v in obj:
                out += refs(v)
        return out
    for path, ops in sorted(doc["paths"].items()):
        for method, op in sorted((ops or {}).items()):
            if method.lower() not in ("get", "post", "put", "patch", "delete"):
                continue
            nid = f"{method.upper()} {path}"
            st["nodes"].append({"id": nid, "kind": "endpoint", "label": nid,
                                "attrs": {"summary": (op or {}).get("summary", ""), "operationId": (op or {}).get("operationId", "")}})
            for kind, part in (("request", (op or {}).get("requestBody")), ("response", (op or {}).get("responses"))):
                for r in sorted(set(refs(part))):
                    if f"schema:{r}" in known:
                        st["edges"].append({"id": f"a{len(st['edges']) + 1}", "source": nid, "target": f"schema:{r}", "kind": kind,
                                            "label": kind, "attrs": {}})
    for n in list(st["nodes"]):
        if n["kind"] == "schema":
            for c in n["attrs"]["columns"]:
                if f"schema:{c['type']}" in known:
                    st["edges"].append({"id": f"a{len(st['edges']) + 1}", "source": n["id"], "target": f"schema:{c['type']}",
                                        "kind": "contains", "label": c["name"], "attrs": {}})
    out = normalise(st)
    out["attrs"] = {"title": (doc.get("info") or {}).get("title", ""), "version": (doc.get("info") or {}).get("version", "")}
    return out


# ---------------------------------------------------------------- JSON graph and SKOS

def parse_json_graph(text: str) -> dict:
    try:
        d = json.loads(text)
    except json.JSONDecodeError as e:
        raise FormatError(f"Not valid JSON: {e.msg}", e.lineno)
    out = normalise(d)
    if isinstance(d.get("attrs"), dict):
        out["attrs"] = d["attrs"]
    return out


def to_json_graph(st: dict) -> str:
    return json.dumps(st, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def _ttl(v) -> str:
    return str(v).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def to_skos(st: dict, base: str = "https://example.invalid/vocab/") -> str:
    out = ["@prefix skos: <http://www.w3.org/2004/02/skos/core#> .", f"@prefix v: <{base}> .", ""]
    for n in sorted(st["nodes"], key=lambda n: n["id"]):
        a = n["attrs"]
        lines = [f"v:{_slug(n['id'])} a skos:Concept"]
        for lang in ("en", "nl"):
            if a.get(f"pref_{lang}"):
                lines.append(f'  skos:prefLabel "{_ttl(a[f"pref_{lang}"])}"@{lang}')
            for alt in a.get(f"alt_{lang}") or []:
                lines.append(f'  skos:altLabel "{_ttl(alt)}"@{lang}')
        if not any(a.get(f"pref_{l}") for l in ("en", "nl")):
            lines.append(f'  skos:prefLabel "{_ttl(n["label"])}"@en')
        if a.get("definition"):
            lines.append(f'  skos:definition "{_ttl(a["definition"])}"@en')
        for e in st["edges"]:
            if e["source"] == n["id"] and e["kind"] == "broader":
                lines.append(f"  skos:broader v:{_slug(e['target'])}")
            if e["source"] == n["id"] and e["kind"] == "related":
                lines.append(f"  skos:related v:{_slug(e['target'])}")
        out.append(" ;\n".join(lines) + " .\n")
    return "\n".join(out)


def matrix(st: dict, row_kinds: set | None = None, col_kinds: set | None = None) -> dict:
    """Adjacency matrix perspective: rows × columns with the edge labels in the cells."""
    nodes = {n["id"]: n for n in st["nodes"]}
    rws = sorted([n for n in st["nodes"] if not row_kinds or n["kind"] in row_kinds], key=lambda n: n["id"])
    cls = sorted([n for n in st["nodes"] if not col_kinds or n["kind"] in col_kinds], key=lambda n: n["id"])
    cells = {}
    for e in st["edges"]:
        if e["source"] in nodes and e["target"] in nodes:
            cells.setdefault(f"{e['source']}|{e['target']}", []).append(e["label"] or e["kind"])
    return {"rows": [{"id": n["id"], "label": n["label"], "kind": n["kind"]} for n in rws],
            "columns": [{"id": n["id"], "label": n["label"], "kind": n["kind"]} for n in cls], "cells": cells}


PARSERS = {"sql_ddl": parse_sql, "mermaid_er": parse_mermaid_er, "mermaid_flow": parse_mermaid_flow, "n8n_json": parse_n8n,
           "openapi_json": parse_openapi, "json_graph": parse_json_graph}
GENERATORS = {"sql_ddl": to_sql, "mermaid_er": to_mermaid_er, "mermaid_flow": to_mermaid_flow, "json_graph": to_json_graph}
# formats whose source can be regenerated from the structure without losing meaning
ROUND_TRIP = {"sql_ddl", "mermaid_er", "mermaid_flow", "json_graph"}


def detect(filename: str, text: str) -> str:
    f = (filename or "").lower()
    t = text.lstrip()
    if f.endswith(".sql") or re.search(r"create\s+table", t[:4000], re.I):
        return "sql_ddl"
    if f.endswith((".mmd", ".mermaid", ".md")) or t.startswith(("erDiagram", "flowchart", "graph ")):
        return "mermaid_er" if t.lower().startswith("erdiagram") else "mermaid_flow"
    if t.startswith("{"):
        try:
            d = json.loads(t)
        except json.JSONDecodeError:
            return "json_graph"
        if isinstance(d, dict) and "connections" in d and "nodes" in d:
            return "n8n_json"
        if isinstance(d, dict) and ("openapi" in d or "swagger" in d):
            return "openapi_json"
        return "json_graph"
    raise FormatError("Unrecognised file. Supported: .sql (PostgreSQL DDL), Mermaid erDiagram/flowchart, n8n workflow JSON, "
                      "OpenAPI JSON, or a JSON graph with nodes and edges.")
