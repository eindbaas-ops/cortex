"""Real codebase: read a repository on this machine and keep observed design objects in step with it.

Read-only. Files are read and `git rev-parse` / `git status` are run; nothing in the repository is written.
Every object made here has design_state 'observed' and a code_ref (repository, path, line, commit), so it is never
confused with intended design. A sync is idempotent: unchanged code changes nothing.

What a sync observes:
- components: Swift package targets (Sources/<target>), web apps (web/<app>) and browser extensions
  (extensions/<name>), each a service object with its files, line count and public types;
- tests: CORTEX self-tests (`test("…") {`), XCTest methods and pytest functions, each a test object;
- the database schema the code creates: SQL in Swift migrations (`migrateToV<n>`) is replayed into an
  in-memory SQLite database and recorded as a catalogue snapshot, then mirrored as table and column objects;
- documentation: Markdown files, through a real folder connector (sources and passages for retrieval).

Test results come in separately (`import_test_run`) from the real output of a run on this machine.
"""
from __future__ import annotations

import os
import re
import sqlite3
import subprocess
from datetime import datetime, timezone
from pathlib import Path

from sqlalchemy.engine import Connection

from . import catalog, core, folder_source
from .core import ApiError
from .db import execute, row, rows

SKIP = folder_source.SKIP_DIRS
PUBLIC_TYPE = re.compile(r"^\s*(?:public|open)\s+(?:final\s+)?(?:struct|class|enum|protocol|actor|extension)\s+(\w+)", re.M)
SELF_TEST = re.compile(r'^\s*test\("((?:[^"\\]|\\.)+)"\)\s*\{', re.M)
XCTEST = re.compile(r"^\s*func\s+(test\w+)\s*\(", re.M)
PYTEST = re.compile(r"^\s*def\s+(test_\w+)\s*\(", re.M)
MIGRATION_FN = re.compile(r"func\s+migrateToV(\d+)\s*\(\)[^{]*\{(.*?)\n    \}", re.S)
SQL_BLOCK = re.compile(r'executeScript\("""\n(.*?)\n\s*"""\)', re.S)
CODE_EXT = (".swift", ".js", ".ts", ".tsx", ".py", ".html", ".css")


def _git(root: Path, *args: str) -> str:
    try:
        # --no-optional-locks: `git status` must not refresh the repository's index; reading leaves it untouched
        r = subprocess.run(["git", "--no-optional-locks", "-C", str(root), *args], capture_output=True, text=True, timeout=15,
                           env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"})
        return r.stdout.strip() if r.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def git_info(root: Path) -> dict:
    status = _git(root, "status", "--porcelain")
    return {"commit": _git(root, "rev-parse", "HEAD"), "branch": _git(root, "rev-parse", "--abbrev-ref", "HEAD"),
            "remote": _git(root, "config", "--get", "remote.origin.url"),
            "uncommitted": len([l for l in status.splitlines() if l.strip()])}


def _files(d: Path, exts=CODE_EXT) -> list[Path]:
    out = []
    for dirpath, dirnames, filenames in os.walk(d, followlinks=False):
        dirnames[:] = sorted(x for x in dirnames if x not in SKIP and not x.startswith("."))
        out += [Path(dirpath) / f for f in sorted(filenames) if f.endswith(exts) and not (Path(dirpath) / f).is_symlink()]
    return out


def _read(p: Path) -> str:
    try:
        if p.stat().st_size > folder_source.MAX_BYTES:
            return ""
        return p.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def _summary(d: Path, files: list[Path]) -> str:
    """The component's own description: its README, its manifest, or the first doc comment in its main file."""
    readme = d / "README.md"
    if readme.exists():
        for para in re.split(r"\n\s*\n", _read(readme)):
            para = para.strip()
            if para and not para.startswith(("#", "!", "[", "<")):
                return " ".join(para.split())[:400]
    for mf in (d / "manifest.json", d / "manifest.webmanifest", d / "package.json"):
        if mf.exists():
            m = re.search(r'"description"\s*:\s*"([^"]{12,})"', _read(mf))
            if m:
                return m.group(1)
    suffix = re.sub(r"^[A-Z][a-z]+(?=[A-Z])", "", d.name)  # CortexStore -> Store
    main = [f for f in files if f.stem in (d.name, "main", "index", "app", "background")
            or (suffix != d.name and f.stem.endswith(suffix))]
    rest = sorted((f for f in files if f not in main), key=lambda f: -len(PUBLIC_TYPE.findall(_read(f))))
    # best: a doc-comment block written directly above a public type, read as a paragraph
    for f in main + rest:
        if f.suffix != ".swift":
            continue
        lines = _read(f).splitlines()
        for i, line in enumerate(lines):
            if not re.match(r"^\s*public\s+(?:final\s+)?(?:class|struct|enum|actor|protocol)\b", line):
                continue
            block, j = [], i - 1
            while j >= 0 and lines[j].strip().startswith("///"):
                block.insert(0, lines[j].strip()[3:].strip())
                j -= 1
            text = " ".join(x for x in block if x and not x.startswith(("-", "#", "`"))).strip()
            if len(text) >= 30:
                sentences = re.split(r"(?<=[.!?])\s+", text)
                return " ".join(sentences[:2])[:400]
    for f in main + rest:
        if f.suffix in (".css", ".html"):
            continue
        for line in _read(f).splitlines()[:40]:
            m = re.match(r"^\s*(?:///|//|#)\s*([A-Za-z`].{11,})$", line)
            if m and not m.group(1).lower().startswith(("copyright", "swift-tools", "!/", "-*-", "mark:", "todo")):
                return m.group(1).strip()
    return ""


def components(root: Path) -> list[dict]:
    found = []
    src = root / "Sources"
    if (root / "Package.swift").exists() and src.is_dir():
        for d in sorted(x for x in src.iterdir() if x.is_dir()):
            found.append(("swift target", d))
    for parent, kind in (("web", "web app"), ("extensions", "browser extension")):
        if (root / parent).is_dir():
            for d in sorted(x for x in (root / parent).iterdir() if x.is_dir() and not x.name.startswith(".")):
                found.append((kind, d))
    out = []
    for kind, d in found:
        files = _files(d)
        if not files:
            continue
        text = {f: _read(f) for f in files}
        types = sorted({m for t in text.values() for m in PUBLIC_TYPE.findall(t)})
        rel = d.relative_to(root).as_posix()
        out.append({"name": d.name, "kind": kind, "path": rel, "files": len(files),
                    "lines": sum(t.count("\n") + 1 for t in text.values()),
                    "summary": _summary(d, files), "public_types": types[:40]})
    return out


def tests(root: Path) -> list[dict]:
    out = []
    for f in _files(root, (".swift", ".py")):
        rel = f.relative_to(root).as_posix()
        if f.suffix == ".py" and "test" not in f.name:
            continue
        t = _read(f)
        for rx, kind in ((SELF_TEST, "integration"), (XCTEST, "unit"), (PYTEST, "unit")):
            if rx is SELF_TEST and f.suffix != ".swift":
                continue
            for m in rx.finditer(t):
                name = m.group(1).replace('\\"', '"')
                out.append({"name": name, "path": rel, "line": t.count("\n", 0, m.start()) + 1, "kind": kind,
                            "runner": "CortexSelfTest" if rx is SELF_TEST else ("XCTest" if rx is XCTEST else "pytest")})
    return out


def schema_from_code(root: Path) -> tuple[list[str], str | None, list[str]]:
    """Replay SQL from Swift `migrateToV<n>` functions, in version order, into an in-memory database."""
    blocks = []
    for f in _files(root, (".swift",)):
        t = _read(f)
        for m in MIGRATION_FN.finditer(t):
            for sql in SQL_BLOCK.findall(m.group(2)):
                blocks.append((int(m.group(1)), f.relative_to(root).as_posix(), sql))
    if not blocks:
        return [], None, []
    blocks.sort(key=lambda b: b[0])
    db = Path(os.environ.get("TMPDIR", "/tmp")) / f"explorer-schema-{os.getpid()}.sqlite"
    if db.exists():
        db.unlink()
    c = sqlite3.connect(db)
    notes = []
    try:
        for v, rel, sql in blocks:
            try:
                c.executescript(sql)
            except sqlite3.Error as e:  # e.g. FTS5 missing in this build: record it, keep the rest
                notes.append(f"v{v} ({rel}): {e}")
        c.commit()
        # full-text index internals are implementation detail, not schema anyone designs
        virtual = [vt for (vt,) in c.execute("select name from sqlite_master where sql like 'CREATE VIRTUAL TABLE%'")]
        for vt in virtual:
            notes.append(f"{vt} is a virtual (full-text) table; its internal tables are left out")
    finally:
        c.close()
    return notes + [f"replayed {len(blocks)} migration block(s): " + ", ".join(f"v{v}" for v, *_ in blocks)], str(db), virtual


# ---------------------------------------------------------------- sync into a project

def _observed(conn, pid, type_key: str, key: str, value: str) -> dict | None:
    return row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key=:t
                         and o.design_state='observed' and o.attributes->'code_ref'->>:k = :v""",
               p=pid, t=type_key, k=key, v=value)


HUMAN_FIELDS = ("responsibility", "description", "expected")


def _upsert(conn, actor, pid, type_key, key, value, title, attrs, reason, counts) -> dict:
    """Create or refresh an observed object. Fields a person may have written (responsibility, description,
    expected) are only filled when empty, so a sync never overwrites someone's wording."""
    attrs = {k: v for k, v in attrs.items() if v not in ("", None, [], {})}  # stored objects never keep empty values
    cur = _observed(conn, pid, type_key, key, value)
    if not cur:
        o = core.create_object(conn, actor, pid, type_key, title, attrs, status="open", design_state="observed", reason=reason)
        counts["created"] += 1
        return o
    if cur["retired_at"] is not None:
        cur = core.restore_object(conn, actor, cur["id"])
    prev = cur["attributes"].get("code_ref") or {}
    attrs = {k: v for k, v in attrs.items()
             if not (k in HUMAN_FIELDS and cur["attributes"].get(k) and cur["attributes"][k] != prev.get(f"generated_{k}"))}
    same = cur["title"] == title and all(cur["attributes"].get(k) == v for k, v in attrs.items())
    if same:
        counts["unchanged"] += 1
        return cur
    counts["updated"] += 1
    return core.update_object(conn, actor, cur["id"], cur["lock_version"], {"title": title, "attributes": attrs}, reason)


def _retire_missing(conn, actor, pid, type_key, key, seen: set, repo: str, counts):
    for o in rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key=:t
                            and o.design_state='observed' and o.retired_at is null and o.attributes->'code_ref'->>'repository'=:r""",
                  p=pid, t=type_key, r=repo):
        if (o["attributes"].get("code_ref") or {}).get(key) not in seen:
            core.retire_object(conn, actor, o["id"], o["lock_version"], "No longer in the repository")
            counts["retired"] += 1


def sync(conn: Connection, actor: dict, project_id, path: str, docs: bool = True) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Only a workspace owner can read a repository on this machine.")
    root = folder_source.check_path(path)
    g = git_info(root)
    repo = g["remote"] or str(root)
    commit = g["commit"] or "unknown"
    reason = f"Observed in {root.name} at {commit[:7]}"
    report = {"repository": repo, "path": str(root), "commit": commit, "branch": g["branch"], "uncommitted_files": g["uncommitted"]}

    # components
    cc = {"created": 0, "updated": 0, "unchanged": 0, "retired": 0}
    seen = set()
    for m in components(root):
        seen.add(m["path"])
        attrs = {"responsibility": m["summary"] or f"{m['kind']} {m['name']}", "owning_system": root.name,
                 "interface": ", ".join(m["public_types"]),
                 "code_ref": {"repository": repo, "root": str(root), "path": m["path"], "commit": commit, "kind": m["kind"],
                              "generated_responsibility": m["summary"] or f"{m['kind']} {m['name']}"},
                 "metrics": {"files": m["files"], "lines": m["lines"]}}
        _upsert(conn, actor, p["id"], "service", "path", m["path"], m["name"], attrs, reason, cc)
    _retire_missing(conn, actor, p["id"], "service", "path", seen, repo, cc)
    report["components"] = cc

    # tests
    tc = {"created": 0, "updated": 0, "unchanged": 0, "retired": 0}
    seen = set()
    for t in tests(root):
        tid = f"{t['path']}::{t['name']}"
        seen.add(tid)
        attrs = {"kind": t["kind"], "location": f"{t['path']}:{t['line']}",
                 "code_ref": {"repository": repo, "path": t["path"], "line": t["line"], "commit": commit,
                              "test_id": tid, "runner": t["runner"]}}
        _upsert(conn, actor, p["id"], "test", "test_id", tid, t["name"][:300], attrs, reason, tc)
    _retire_missing(conn, actor, p["id"], "test", "test_id", seen, repo, tc)
    report["tests"] = tc

    # schema created by the code
    notes, db, virtual = schema_from_code(root)
    report["schema"] = {"notes": notes}
    if db:
        try:
            content, cov, _ = catalog.inspect_sqlite(db, f"{root.name} (from code)")
        finally:
            Path(db).unlink(missing_ok=True)
        shadow = {f"{v}_{x}" for v in virtual for x in ("data", "idx", "content", "docsize", "config")}
        for s in content["schemas"]:
            s["tables"] = [t for t in s["tables"] if t["name"] not in shadow]
        report["schema"].update(_record_schema(conn, actor, p, repo, commit, root.name, content, cov, reason))

    # documentation through a real folder connector
    if docs:
        from .lab import ingest
        c = ingest.create_folder_connector(conn, actor, p["id"], f"{root.name} docs", str(root), ["*.md"], "internal", "approved")
        r = ingest.run(conn, actor, c["id"], "sync")
        report["docs"] = {"connector_id": str(c["id"]), **r["stats"]}
    core.audit(conn, actor, p["workspace_id"], p["id"], "sync", "project", p["id"],
               f"Read {root.name} at {commit[:7]}: {_said(cc, 'component')}; {_said(tc, 'test')}")
    return report


def _said(c: dict, noun: str) -> str:
    total = sum(c[k] for k in ("created", "updated", "unchanged"))
    changes = [f"{c[k]} {k}" for k in ("created", "updated", "retired") if c[k]]
    return f"{total} {noun}{'' if total == 1 else 's'}" + (f" ({', '.join(changes)})" if changes else ", no changes")


def _record_schema(conn, actor, p, repo, commit, name, content, cov, reason) -> dict:
    src = row(conn, "select * from catalog_source where workspace_id=:w and name=:n", w=p["workspace_id"], n=f"{name} (from code)")
    if not src:
        src = catalog.create_source(conn, actor, p["workspace_id"], {
            "name": f"{name} (from code)", "engine": "sqlite", "environment": "development",
            "database_name": f"{name} (from code)", "owning_repo": repo,
            "description": "Schema the code creates, replayed from its migrations into a scratch database."})
    h = catalog.content_hash(content)
    last = row(conn, "select id, label, content_sha256 from catalog_snapshot where source_id=:s order by taken_at desc limit 1", s=src["id"])
    if last and last["content_sha256"] == h:
        snap = last
        snap_state = "unchanged"
    else:
        label = f"code {commit[:7]}"
        if row(conn, "select 1 as x from catalog_snapshot where source_id=:s and label=:l", s=src["id"], l=label):
            label += " " + datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
        snap = catalog.save_snapshot(conn, actor, src, label, "observed", content, cov, commit)
        snap_state = "new"
    # mirror tables and columns as observed design objects
    counts = {"created": 0, "updated": 0, "unchanged": 0, "retired": 0}
    seen_t, seen_c = set(), set()
    for s in content["schemas"]:
        for t in s["tables"]:
            tid = catalog.logical_id("sqlite", content["database"], s["name"], t["name"])
            seen_t.add(tid)
            to = _upsert(conn, actor, p["id"], "db_table", "logical_id", tid, t["name"],
                         {"logical_id": tid, "schema_name": s["name"], "table_name": t["name"], "source": f"{name} (from code)",
                          "code_ref": {"repository": repo, "commit": commit, "logical_id": tid}}, reason, counts)
            for col in t["columns"]:
                cid = catalog.logical_id("sqlite", content["database"], s["name"], t["name"], col["name"])
                seen_c.add(cid)
                co = _upsert(conn, actor, p["id"], "db_column", "logical_id", cid, f"{t['name']}.{col['name']}",
                             {"logical_id": cid, "data_type": col["type"] or "any", "nullable": bool(col["nullable"]),
                              "source": f"{name} (from code)",
                              "code_ref": {"repository": repo, "commit": commit, "logical_id": cid}}, reason, counts)
                if not row(conn, """select 1 as x from design_link where source_id=:a and target_id=:b and type_key='has_column'
                                    and retired_at is null""", a=to["id"], b=co["id"]):
                    core.create_link(conn, actor, "has_column", to["id"], co["id"], reason=reason)
    _retire_missing(conn, actor, p["id"], "db_table", "logical_id", seen_t, repo, counts)
    _retire_missing(conn, actor, p["id"], "db_column", "logical_id", seen_c, repo, counts)
    return {"catalog_source_id": str(src["id"]), "snapshot_id": str(snap["id"]), "snapshot": snap_state,
            "tables": len(seen_t), "columns": len(seen_c), "objects": counts}


# ---------------------------------------------------------------- real test results

RESULT_LINE = re.compile(r"^\s*([✓✗])\s+(.+?)\s*$")
SUMMARY = re.compile(r"(\d+)\s+checks passed,\s+(\d+)\s+failed")


def parse_selftest(output: str) -> tuple[dict[str, str], dict]:
    """CortexSelfTest output → {test name: passed|failed}. Assertion lines ('✗ line 12: …') are not test names."""
    res = {}
    for line in output.splitlines():
        m = RESULT_LINE.match(line)
        if not m or re.match(r"line \d+:", m.group(2)):
            continue
        name = m.group(2)
        if " threw: " in name and m.group(1) == "✗":
            name = name.split(" threw: ")[0]
        res[name] = "passed" if m.group(1) == "✓" else "failed"
    s = SUMMARY.search(output)
    return res, ({"checks_passed": int(s.group(1)), "checks_failed": int(s.group(2))} if s else {})


def import_test_run(conn: Connection, actor: dict, project_id, body: dict) -> dict:
    """Record a real test run. Only names the run reported are updated; tests it did not mention are listed."""
    p = core.load_project(conn, actor, project_id, write=True)
    output = body.get("output") or ""
    commit = (body.get("commit") or "").strip().lower()
    if not output.strip() or not re.fullmatch(r"[0-9a-f]{7,40}", commit):
        raise ApiError(422, "invalid_run", "Give the run's full output and the commit it ran at.")
    results, summary = parse_selftest(output)
    if not results:
        raise ApiError(422, "no_results", "No '✓ name' or '✗ name' lines found in the output.")
    ran_at = body.get("ran_at") or datetime.now(timezone.utc).isoformat(timespec="seconds")
    runner = (body.get("runner") or "CortexSelfTest")[:80]
    tests_ = rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='test'
                            and o.design_state='observed' and o.retired_at is null""", p=p["id"])
    by_name = {t["title"]: t for t in tests_}
    updated, unknown = [], []
    for name, outcome in results.items():
        t = by_name.get(name[:300])
        if not t:
            unknown.append(name)
            continue
        lr = {"commit": commit, "outcome": outcome, "ran_at": ran_at, "runner": runner}
        if t["attributes"].get("last_run") != lr:
            core.update_object(conn, actor, t["id"], t["lock_version"], {"attributes": {"last_run": lr}},
                               f"{runner} at {commit[:7]}: {outcome}")
        updated.append({"test": t["stable_id"], "name": name, "outcome": outcome})
    not_run = sorted(set(by_name) - set(results))
    core.audit(conn, actor, p["workspace_id"], p["id"], "evidence", "project", p["id"],
               f"Recorded {runner} run at {commit[:7]}: {sum(1 for u in updated if u['outcome'] == 'passed')} passed, "
               f"{sum(1 for u in updated if u['outcome'] == 'failed')} failed", "", {"commit": commit})
    return {"commit": commit, "runner": runner, "ran_at": ran_at, "summary": summary, "updated": updated,
            "unknown": unknown, "not_in_run": not_run, "simulated": False}
