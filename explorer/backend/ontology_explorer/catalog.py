"""Schema catalogue: read-only metadata inspection, snapshots, comparison and change proposals.

Safety rules, enforced here:
- A source names an environment variable holding a least-privileged DSN. Credentials are never stored.
- PostgreSQL inspection runs in a READ ONLY transaction with a statement timeout and reads pg_catalog only.
  It never executes DDL and never selects from application tables (no row sampling).
- SQLite inspection opens the file with mode=ro and reads PRAGMA metadata only.
- Metadata that was not collected is recorded as unknown in the snapshot's coverage, never as absent.
"""
from __future__ import annotations

import hashlib
import json
import os
import sqlite3
from datetime import datetime, timezone

from sqlalchemy.engine import Connection

from .core import ApiError, audit, impact, require_workspace
from .db import jsonb, row, rows

COVERAGE_PG = {
    "schemas": "complete", "tables": "complete", "columns": "complete", "primary_keys": "complete",
    "foreign_keys": "complete", "unique_constraints": "complete", "check_constraints": "complete",
    "indexes": "complete", "views": "names and columns only", "triggers": "unknown (not collected)",
    "privileges": "unknown (not collected)", "row_counts": "not collected (no row sampling)",
    "migration_history": "alembic_version if present and readable, otherwise unknown",
}
COVERAGE_SQLITE = {
    "tables": "complete", "columns": "complete", "primary_keys": "complete", "foreign_keys": "complete",
    "indexes": "complete", "unique_constraints": "via unique indexes", "check_constraints": "unknown (not parsed)",
    "triggers": "unknown (not collected)", "row_counts": "not collected (no row sampling)",
}


def logical_id(engine: str, database: str, schema: str, table: str, column: str | None = None) -> str:
    base = f"{'pg' if engine == 'postgresql' else engine}:{database}/{schema}.{table}"
    return base + (f".{column}" if column else "")


def content_hash(content: dict) -> str:
    return hashlib.sha256(json.dumps(content, sort_keys=True).encode()).hexdigest()


def _norm(content: dict) -> dict:
    for s in content["schemas"]:
        s["tables"].sort(key=lambda t: t["name"])
        for t in s["tables"]:
            t["columns"].sort(key=lambda c: c.get("position", 0))
            for k in ("foreign_keys", "indexes", "checks", "unique"):
                t.setdefault(k, [])
                t[k].sort(key=lambda x: json.dumps(x, sort_keys=True))
            t.setdefault("primary_key", [])
    content["schemas"].sort(key=lambda s: s["name"])
    return content


# ---------------------------------------------------------------- inspection

def inspect_postgres(dsn: str, database_name: str, schemas: list[str] | None = None) -> tuple[dict, dict, str]:
    import psycopg
    with psycopg.connect(dsn, connect_timeout=5, autocommit=False) as c:
        cur = c.cursor()
        cur.execute("set transaction read only")
        cur.execute("set local statement_timeout = '5s'")
        cur.execute("""select n.nspname from pg_namespace n where n.nspname not like 'pg\\_%' and n.nspname <> 'information_schema'
                       order by 1""")
        names = [r[0] for r in cur.fetchall() if not schemas or r[0] in schemas]
        out = {"engine": "postgresql", "database": database_name, "schemas": []}
        for s in names:
            cur.execute("""select c.oid, c.relname, case c.relkind when 'r' then 'table' when 'p' then 'table' when 'v' then 'view'
                           when 'm' then 'materialized_view' end, obj_description(c.oid, 'pg_class')
                           from pg_class c join pg_namespace n on n.oid=c.relnamespace
                           where n.nspname=%s and c.relkind in ('r','p','v','m') order by c.relname""", (s,))
            tables = []
            for oid, tname, kind, comment in cur.fetchall():
                cur.execute("""select a.attname, format_type(a.atttypid, a.atttypmod), not a.attnotnull, pg_get_expr(d.adbin, d.adrelid), a.attnum,
                               col_description(a.attrelid, a.attnum)
                               from pg_attribute a left join pg_attrdef d on d.adrelid=a.attrelid and d.adnum=a.attnum
                               where a.attrelid=%s and a.attnum>0 and not a.attisdropped order by a.attnum""", (oid,))
                cols = [{"name": n, "type": t, "nullable": nl, "default": df, "position": pos, **({"comment": cm} if cm else {})}
                        for n, t, nl, df, pos, cm in cur.fetchall()]
                cur.execute("""select con.conname, con.contype, pg_get_constraintdef(con.oid),
                               array(select a.attname from unnest(con.conkey) with ordinality k(n, i)
                                     join pg_attribute a on a.attrelid=con.conrelid and a.attnum=k.n order by k.i),
                               rn.nspname, rc.relname,
                               array(select a.attname from unnest(con.confkey) with ordinality k(n, i)
                                     join pg_attribute a on a.attrelid=con.confrelid and a.attnum=k.n order by k.i)
                               from pg_constraint con left join pg_class rc on rc.oid=con.confrelid
                               left join pg_namespace rn on rn.oid=rc.relnamespace
                               where con.conrelid=%s order by con.conname""", (oid,))
                pk, fks, uniq, checks = [], [], [], []
                for cname, ctype, cdef, ccols, rs, rt, rcols in cur.fetchall():
                    if ctype == "p":
                        pk = list(ccols)
                    elif ctype == "f":
                        fks.append({"name": cname, "columns": list(ccols), "ref_schema": rs, "ref_table": rt, "ref_columns": list(rcols)})
                    elif ctype == "u":
                        uniq.append({"name": cname, "columns": list(ccols)})
                    elif ctype == "c":
                        checks.append({"name": cname, "definition": cdef})
                cur.execute("""select i.relname, ix.indisunique, pg_get_indexdef(ix.indexrelid) from pg_index ix
                               join pg_class i on i.oid=ix.indexrelid where ix.indrelid=%s order by i.relname""", (oid,))
                idx = [{"name": n, "unique": u, "definition": d} for n, u, d in cur.fetchall()]
                tables.append({"name": tname, "kind": kind, "columns": cols, "primary_key": pk, "foreign_keys": fks,
                               "unique": uniq, "checks": checks, "indexes": idx, **({"comment": comment} if comment else {})})
            out["schemas"].append({"name": s, "tables": tables})
        migration = ""
        cur.execute("select to_regclass('public.alembic_version') is not null and has_table_privilege(to_regclass('public.alembic_version'), 'select')")
        if cur.fetchone()[0]:
            cur.execute("select version_num from public.alembic_version")  # migration identifier, not application data
            migration = ",".join(r[0] for r in cur.fetchall())
        c.rollback()
    cov = dict(COVERAGE_PG)
    if not migration:
        cov["migration_history"] = "unknown"
    return _norm(out), cov, (f"alembic:{migration}" if migration else "")


def inspect_sqlite(path: str, database_name: str) -> tuple[dict, dict, str]:
    if not os.path.isfile(path):
        raise ApiError(422, "sqlite_missing", "SQLite file not found.")
    c = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        tables = []
        for (name, kind) in c.execute("select name, type from sqlite_master where type in ('table','view') and name not like 'sqlite_%' order by name"):
            q = name.replace('"', '""')
            cols, pk = [], []
            for cid, cname, ctype, notnull, default, pkpos in c.execute(f'pragma table_info("{q}")'):
                cols.append({"name": cname, "type": ctype or "", "nullable": not notnull and not pkpos, "default": default, "position": cid + 1})
                if pkpos:
                    pk.append((pkpos, cname))
            fks = {}
            for fid, seq, rtable, frm, to, *_ in c.execute(f'pragma foreign_key_list("{q}")'):
                fk = fks.setdefault(fid, {"name": f"fk_{name}_{fid}", "columns": [], "ref_schema": "main", "ref_table": rtable, "ref_columns": []})
                fk["columns"].append(frm)
                fk["ref_columns"].append(to)
            idx, uniq = [], []
            for _, iname, unique, origin, *_ in c.execute(f'pragma index_list("{q}")'):
                icols = [r[2] for r in c.execute(f'pragma index_info("{iname.replace(chr(34), chr(34) * 2)}")')]
                idx.append({"name": iname, "unique": bool(unique), "definition": f"({', '.join(icols)})"})
                if unique and origin == "u":
                    uniq.append({"name": iname, "columns": icols})
            tables.append({"name": name, "kind": "table" if kind == "table" else "view", "columns": cols,
                           "primary_key": [n for _, n in sorted(pk)], "foreign_keys": list(fks.values()), "unique": uniq,
                           "checks": [], "indexes": idx})
    finally:
        c.close()
    return _norm({"engine": "sqlite", "database": database_name, "schemas": [{"name": "main", "tables": tables}]}), dict(COVERAGE_SQLITE), ""


def validate_snapshot_content(content: dict) -> dict:
    if not isinstance(content, dict) or not isinstance(content.get("schemas"), list):
        raise ApiError(422, "invalid_snapshot", "A metadata snapshot needs a 'schemas' list.")
    for s in content["schemas"]:
        if not isinstance(s.get("name"), str) or not isinstance(s.get("tables"), list):
            raise ApiError(422, "invalid_snapshot", "Each schema needs a name and a tables list.")
        for t in s["tables"]:
            if not isinstance(t.get("name"), str) or not isinstance(t.get("columns"), list):
                raise ApiError(422, "invalid_snapshot", f"Table in {s['name']} needs a name and columns.")
            for i, col in enumerate(t["columns"]):
                if not isinstance(col.get("name"), str) or not isinstance(col.get("type"), str):
                    raise ApiError(422, "invalid_snapshot", f"{s['name']}.{t['name']} column {i} needs name and type.")
                col.setdefault("nullable", True)
                col.setdefault("position", i + 1)
    content.setdefault("engine", "snapshot")
    return _norm(content)


# ---------------------------------------------------------------- sources and snapshots

def load_source(conn: Connection, actor: dict, source_id, write: bool = False) -> dict:
    s = row(conn, "select * from catalog_source where id = cast(:id as uuid)", id=str(source_id))
    if not s:
        raise ApiError(404, "not_found", "Catalogue source not found.")
    require_workspace(conn, actor, s["workspace_id"], write)
    return s


def list_sources(conn: Connection, actor: dict, workspace_id) -> list[dict]:
    require_workspace(conn, actor, workspace_id)
    srcs = rows(conn, """select s.id, s.name, s.engine, s.environment, s.database_name, s.dsn_env, s.owning_repo, s.description,
                         (s.dsn_env is not null) as live_configured
                         from catalog_source s where s.workspace_id=:w order by s.name""", w=workspace_id)
    for s in srcs:
        s["dsn_available"] = bool(s["dsn_env"] and os.environ.get(s["dsn_env"]))
        s["snapshots"] = rows(conn, """select id, label, origin, taken_at, content_sha256, migration_ref,
                                       jsonb_array_length(content->'schemas') as schema_count
                                       from catalog_snapshot where source_id=:s order by taken_at, label""", s=s["id"])
    return srcs


def create_source(conn: Connection, actor: dict, workspace_id, data: dict) -> dict:
    require_workspace(conn, actor, workspace_id, write=True)
    if data.get("dsn") or data.get("password"):
        raise ApiError(422, "raw_credentials_refused",
                       "Explorer never stores connection strings or passwords. Put the DSN in an environment variable and give its name.")
    r = row(conn, """insert into catalog_source(workspace_id, name, engine, environment, database_name, dsn_env, owning_repo, description)
                     values (:w,:n,:e,:env,:db,:dsn,:repo,:d) returning *""",
            w=workspace_id, n=data["name"], e=data["engine"], env=data.get("environment", "development"),
            db=data["database_name"], dsn=data.get("dsn_env"), repo=data.get("owning_repo", ""), d=data.get("description", ""))
    return r


def save_snapshot(conn: Connection, actor: dict, source: dict, label: str, origin: str, content: dict, coverage: dict,
                  migration_ref: str = "", taken_at: datetime | None = None) -> dict:
    if row(conn, "select 1 as x from catalog_snapshot where source_id=:s and label=:l", s=source["id"], l=label):
        raise ApiError(409, "duplicate_label", f"A snapshot labelled '{label}' already exists for this source.")
    snap = row(conn, """insert into catalog_snapshot(source_id, label, origin, taken_at, coverage, content, content_sha256, migration_ref, created_by)
                        values (:s,:l,:o,:t,cast(:cov as jsonb),cast(:c as jsonb),:h,:m,:u)
                        returning id, label, origin, taken_at, content_sha256, migration_ref""",
               s=source["id"], l=label, o=origin, t=taken_at or datetime.now(timezone.utc), cov=jsonb(coverage),
               c=jsonb(content), h=content_hash(content), m=migration_ref, u=actor["id"])
    audit(conn, actor, source["workspace_id"], None, "snapshot", "catalog_snapshot", snap["id"],
          f"Catalogue snapshot '{label}' of {source['name']} ({origin})")
    return snap


def inspect_source(conn: Connection, actor: dict, source_id, label: str) -> dict:
    s = load_source(conn, actor, source_id, write=True)
    if s["engine"] == "postgresql":
        if not s["dsn_env"]:
            raise ApiError(422, "no_live_connection", "This source has no configured connection. Import a metadata snapshot instead.")
        dsn = os.environ.get(s["dsn_env"])
        if not dsn:
            raise ApiError(422, "dsn_unavailable", f"Environment variable {s['dsn_env']} is not set for the Explorer process.")
        try:
            content, cov, mig = inspect_postgres(dsn, s["database_name"])
        except ApiError:
            raise
        except Exception as e:  # report without echoing the DSN
            raise ApiError(502, "inspection_failed", f"Inspection failed: {type(e).__name__}")
    elif s["engine"] == "sqlite":
        path = os.environ.get(s["dsn_env"] or "", "")
        content, cov, mig = inspect_sqlite(path, s["database_name"])
    else:
        raise ApiError(422, "snapshot_only", "This source only accepts imported snapshots.")
    return save_snapshot(conn, actor, s, label, "observed", content, cov, mig)


def import_snapshot(conn: Connection, actor: dict, source_id, label: str, payload: dict) -> dict:
    s = load_source(conn, actor, source_id, write=True)
    content = validate_snapshot_content(payload.get("content", payload))
    coverage = payload.get("coverage") or {"all": "as declared by the imported file; unverified"}
    origin = payload.get("origin", "imported")
    if origin not in ("imported", "intended", "synthetic"):
        origin = "imported"
    taken = payload.get("taken_at")
    return save_snapshot(conn, actor, s, label, origin, content, coverage, payload.get("migration_ref", ""),
                         datetime.fromisoformat(taken.replace("Z", "+00:00")) if taken else None)


def load_snapshot(conn: Connection, actor: dict, snapshot_id) -> dict:
    snap = row(conn, """select sn.*, s.name as source_name, s.engine, s.database_name, s.workspace_id, s.environment, s.owning_repo
                        from catalog_snapshot sn join catalog_source s on s.id=sn.source_id where sn.id=cast(:id as uuid)""", id=str(snapshot_id))
    if not snap:
        raise ApiError(404, "not_found", "Snapshot not found.")
    require_workspace(conn, actor, snap["workspace_id"])
    return snap


def _mapped(conn, workspace_id, ids: list[str]) -> dict:
    if not ids:
        return {}
    return {r["logical_id"]: r for r in rows(conn, """select id, stable_id, title, type_key, project_id, attributes->>'logical_id' as logical_id
                                                    from design_object where workspace_id=:w and retired_at is null
                                                    and attributes->>'logical_id' = any(:ids)""", w=workspace_id, ids=ids)}


def snapshot_view(conn: Connection, actor: dict, snapshot_id) -> dict:
    snap = load_snapshot(conn, actor, snapshot_id)
    eng = snap["engine"] if snap["engine"] != "snapshot" else snap["content"].get("engine", "snapshot")
    ids = []
    for s in snap["content"]["schemas"]:
        for t in s["tables"]:
            t["logical_id"] = logical_id(eng, snap["database_name"], s["name"], t["name"])
            ids.append(t["logical_id"])
            for c in t["columns"]:
                c["logical_id"] = logical_id(eng, snap["database_name"], s["name"], t["name"], c["name"])
                ids.append(c["logical_id"])
    m = _mapped(conn, snap["workspace_id"], ids)
    snap["design_objects"] = {k: {kk: str(vv) if kk in ("id", "project_id") else vv for kk, vv in v.items()} for k, v in m.items()}
    return snap


# ---------------------------------------------------------------- comparison

def _index(content: dict, eng: str, db: str) -> tuple[dict, dict]:
    tables, cols = {}, {}
    for s in content["schemas"]:
        for t in s["tables"]:
            tid = logical_id(eng, db, s["name"], t["name"])
            tables[tid] = {"schema": s["name"], "table": t["name"], "kind": t.get("kind", "table")}
            for c in t["columns"]:
                cols[logical_id(eng, db, s["name"], t["name"], c["name"])] = {
                    "schema": s["name"], "table": t["name"], "table_id": tid, "column": c["name"], "type": c["type"],
                    "nullable": c.get("nullable", True)}
    return tables, cols


def _classify(a: dict, b: dict, table_id: str) -> tuple[str, str]:
    oa, ob = a["origin"], b["origin"]
    for snap in (a, b):
        gaps = snap["coverage"].get("unreadable_tables", [])
        if any(table_id.endswith("/" + g) or table_id.endswith("." + g) for g in gaps):
            return "inspection_gap", f"Snapshot '{snap['label']}' could not read this table; the difference may not be real."
    if "synthetic" in (oa, ob):
        return "synthetic", "One side is a synthetic snapshot made for demonstration; this is not an observed change."
    if "intended" in (oa, ob):
        return "planned_change", "One side is the intended design; the difference is planned, not observed in a database."
    if oa == ob == "observed":
        return "observed_change", "Both sides were inspected from a live database; the schema changed between them."
    return "imported_difference", "At least one side is an imported file whose accuracy Explorer has not verified."


def compare(conn: Connection, actor: dict, a_id, b_id) -> dict:
    a, b = load_snapshot(conn, actor, a_id), load_snapshot(conn, actor, b_id)
    if a["workspace_id"] != b["workspace_id"]:
        raise ApiError(422, "cross_workspace_reference", "Snapshots must belong to the same workspace.")
    ea = a["engine"] if a["engine"] != "snapshot" else a["content"].get("engine", "snapshot")
    eb = b["engine"] if b["engine"] != "snapshot" else b["content"].get("engine", "snapshot")
    ta, ca = _index(a["content"], ea, a["database_name"])
    tb, cb = _index(b["content"], eb, b["database_name"])
    changes = []
    for t in sorted(set(ta) - set(tb)):
        k, why = _classify(a, b, t)
        changes.append({"change": "table_removed", "logical_id": t, "table_id": t, "classification": k, "explanation": why})
    for t in sorted(set(tb) - set(ta)):
        k, why = _classify(a, b, t)
        changes.append({"change": "table_added", "logical_id": t, "table_id": t, "classification": k, "explanation": why})
    removed = [c for c in sorted(set(ca) - set(cb)) if ca[c]["table_id"] in tb]
    added = [c for c in sorted(set(cb) - set(ca)) if cb[c]["table_id"] in ta]
    for c in removed:
        k, why = _classify(a, b, ca[c]["table_id"])
        cand = [x for x in added if cb[x]["table_id"] == ca[c]["table_id"] and cb[x]["type"] == ca[c]["type"]]
        changes.append({"change": "column_removed", "logical_id": c, "table_id": ca[c]["table_id"], "old_type": ca[c]["type"],
                        "classification": k, "explanation": why,
                        "possible_rename_to": cand[0] if len(cand) == 1 else None})
    for c in added:
        k, why = _classify(a, b, cb[c]["table_id"])
        cand = [x for x in removed if ca[x]["table_id"] == cb[c]["table_id"] and ca[x]["type"] == cb[c]["type"]]
        changes.append({"change": "column_added", "logical_id": c, "table_id": cb[c]["table_id"], "new_type": cb[c]["type"],
                        "classification": k, "explanation": why,
                        "possible_rename_from": cand[0] if len(cand) == 1 else None})
    for c in sorted(set(ca) & set(cb)):
        if ca[c]["type"] != cb[c]["type"]:
            k, why = _classify(a, b, ca[c]["table_id"])
            changes.append({"change": "type_changed", "logical_id": c, "table_id": ca[c]["table_id"], "old_type": ca[c]["type"],
                            "new_type": cb[c]["type"], "classification": k, "explanation": why})
        if ca[c]["nullable"] != cb[c]["nullable"]:
            k, why = _classify(a, b, ca[c]["table_id"])
            changes.append({"change": "nullability_changed", "logical_id": c, "table_id": ca[c]["table_id"],
                            "old_nullable": ca[c]["nullable"], "new_nullable": cb[c]["nullable"], "classification": k, "explanation": why})
    mapped = _mapped(conn, a["workspace_id"], [c["logical_id"] for c in changes])
    for ch in changes:
        obj = mapped.get(ch["logical_id"])
        ch["design_object"] = {"id": str(obj["id"]), "stable_id": obj["stable_id"], "title": obj["title"]} if obj else None
        if obj:
            imp = impact(conn, actor, obj["id"])
            ch["affected"] = imp["affected"]
            ch["affected_requirements"] = [i for i in imp["affected"] if i["type_key"] == "requirement"]
            ch["unknowns"] = imp["unknowns"]
        else:
            ch["affected"], ch["affected_requirements"] = [], []
            ch["unknowns"] = ["No design object carries this logical ID, so its dependents are unknown."]
        ch["review_needed"] = bool(ch.get("possible_rename_to") or ch.get("possible_rename_from"))
    return {"a": {k: a[k] for k in ("id", "label", "origin", "taken_at", "source_name", "content_sha256")} | {"coverage": a["coverage"]},
            "b": {k: b[k] for k in ("id", "label", "origin", "taken_at", "source_name", "content_sha256")} | {"coverage": b["coverage"]},
            "changes": changes,
            "summary": {k: sum(1 for c in changes if c["change"] == k) for k in
                        ("table_added", "table_removed", "column_added", "column_removed", "type_changed", "nullability_changed")}}


def change_proposal(conn: Connection, actor: dict, a_id, b_id) -> dict:
    """A reviewable Markdown proposal for the owning repository. The SQL sketch is never executed."""
    cmp = compare(conn, actor, a_id, b_id)
    a = load_snapshot(conn, actor, a_id)
    repo = a["owning_repo"] or "(owning repository not recorded)"
    L = [f"# Schema change proposal for {repo}", "",
         f"From snapshot **{cmp['a']['label']}** ({cmp['a']['origin']}) to **{cmp['b']['label']}** ({cmp['b']['origin']}) "
         f"of `{a['source_name']}`.", "",
         "> Generated by Ontology Explorer for review. Explorer never runs DDL and never connects with write access. "
         "The executable migration belongs in the owning repository, written and reviewed there.", "", "## Changes", ""]
    sql = []
    for c in cmp["changes"]:
        parts = c["logical_id"].split("/", 1)[1].split(".")
        tbl = ".".join(parts[:2])
        line = f"- **{c['change'].replace('_', ' ')}** `{c['logical_id']}` [{c['classification']}]"
        if c.get("possible_rename_to"):
            line += f" (possible rename to `{c['possible_rename_to']}`: review before treating as a drop)"
        L.append(line)
        if c["affected_requirements"]:
            L.append("  - Affects " + ", ".join(f"{r['stable_id']} {r['title']}" for r in c["affected_requirements"]))
        if c["change"] == "column_added":
            sql.append(f"alter table {tbl} add column {parts[2]} {c['new_type']};")
        elif c["change"] == "column_removed":
            sql.append(f"-- review: alter table {tbl} drop column {parts[2]};")
        elif c["change"] == "type_changed":
            sql.append(f"-- review: alter table {tbl} alter column {parts[2]} type {c['new_type']};")
    L += ["", "## Illustrative SQL (not executed)", "", "```sql"] + (sql or ["-- no column-level changes"]) + ["```", ""]
    return {"markdown": "\n".join(L), "comparison": cmp["summary"]}


def intended_snapshot(conn: Connection, actor: dict, source_id, project_id, label: str) -> dict:
    """Build an 'intended' snapshot from design objects whose logical IDs belong to this source."""
    s = load_source(conn, actor, source_id, write=True)
    eng = "pg" if s["engine"] == "postgresql" else s["engine"]
    prefix = f"{eng}:{s['database_name']}/"
    objs = rows(conn, """select type_key, attributes from design_object where project_id=:p and retired_at is null
                         and type_key in ('db_table','db_column') and attributes->>'logical_id' like :pre""",
                p=project_id, pre=prefix + "%")
    schemas: dict = {}
    for o in objs:
        parts = o["attributes"]["logical_id"][len(prefix):].split(".")
        if len(parts) < 2:
            continue
        sch = schemas.setdefault(parts[0], {})
        t = sch.setdefault(parts[1], {"name": parts[1], "kind": "table", "columns": []})
        if o["type_key"] == "db_column" and len(parts) == 3:
            t["columns"].append({"name": parts[2], "type": o["attributes"].get("data_type", "unknown"),
                                 "nullable": o["attributes"].get("nullable", True), "position": len(t["columns"]) + 1})
    content = _norm({"engine": s["engine"], "database": s["database_name"],
                     "schemas": [{"name": k, "tables": list(v.values())} for k, v in schemas.items()]})
    return save_snapshot(conn, actor, s, label, "intended", content,
                         {"all": "derived from design objects; describes intent, not a database"})
