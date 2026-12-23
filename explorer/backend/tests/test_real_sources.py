"""Real sources: a repository and a folder on this machine, real test output, and MCP proposals."""
import json
import os
import subprocess
import textwrap
from pathlib import Path

import pytest

from ontology_explorer import codebase, folder_source

MIGRATIONS = textwrap.dedent('''\
    import Foundation
    /// Keeps the schema current.
    extension RecordStore {
        private func migrateToV2() throws {
            try db.executeScript("""
            ALTER TABLE notes ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0;
            CREATE TABLE tags (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);
            """)
        }

        private func migrateToV1() throws {
            try db.executeScript("""
            CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '');
            CREATE VIRTUAL TABLE notes_fts USING fts5(title, body);
            """)
        }
    }
''')
SELFTEST = textwrap.dedent('''\
    // Executable test suite for the sample.
    func test(_ name: String, _ body: () throws -> Void) {}
    test("notes save and load") {
    }
    test("tags are unique, even with \\"quotes\\"") {
    }
''')


@pytest.fixture()
def repo(tmp_path, monkeypatch):
    monkeypatch.setenv("EXPLORER_FOLDER_ROOTS", str(tmp_path))
    r = tmp_path / "sample"
    (r / "Sources" / "SampleStore").mkdir(parents=True)
    (r / "Sources" / "SampleSelfTest").mkdir(parents=True)
    (r / "web" / "composer").mkdir(parents=True)
    (r / "docs").mkdir()
    (r / "Package.swift").write_text("// swift-tools-version:5.9\n")
    (r / "Sources" / "SampleStore" / "Migrations.swift").write_text(MIGRATIONS)
    (r / "Sources" / "SampleStore" / "Store.swift").write_text("/// Stores notes in SQLite for the sample app.\npublic final class Store {}\n")
    (r / "Sources" / "SampleSelfTest" / "main.swift").write_text(SELFTEST)
    (r / "web" / "composer" / "manifest.webmanifest").write_text('{"description": "Write into your private workspace."}')
    (r / "web" / "composer" / "app.js").write_text("// app\n")
    (r / "README.md").write_text("# Sample\n\nA sample repository.\n\n## Pairing\n\nA browser pairs once with a single-use code.\n")
    (r / "docs" / "API.md").write_text("---\ntitle: Sample API\n---\n# API\n\nSee [[README]] for pairing.\n")
    subprocess.run(["git", "init", "-q", str(r)], check=True)
    subprocess.run(["git", "-C", str(r), "-c", "user.name=t", "-c", "user.email=t@example.invalid", "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(r), "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "init"], check=True)
    return r


def _project(client, key):
    ws = [w for w in client.get("/api/home").json()["workspaces"] if w["slug"] == "ventures"][0]
    hit = [p for p in ws["projects"] if p["key"] == key]
    if hit:
        return hit[0]["id"]
    r = client.post(f"/api/workspaces/{ws['id']}/projects", json={"key": key, "name": key.title()})
    assert r.status_code == 200, r.text
    return r.json()["id"]


def test_parsers():
    title, ps, meta = folder_source.parse("a.md", "---\ntitle: T\n---\n# Head\n\nOne [[Link|alias]].\n\n## Two\n\nx\n```\n# not a heading\n```\n")
    assert title == "T" and meta["title"] == "T"
    assert [p["heading"] for p in ps] == ["Head", "Two"] and "alias" in ps[0]["body"] and "# not a heading" in ps[1]["body"]
    assert folder_source.language("de regel is dat het niet mag en een fout is") == "nl"
    res, summ = codebase.parse_selftest("✗ line 33: kind\n✗ quick capture\n✓ store saves\n✗ boom threw: x\n\n296 checks passed, 1 failed\n")
    assert res == {"quick capture": "failed", "store saves": "passed", "boom": "failed"}
    assert summ == {"checks_passed": 296, "checks_failed": 1}


def test_folder_outside_allowed_roots_is_refused(client, tmp_path, monkeypatch):
    monkeypatch.setenv("EXPLORER_FOLDER_ROOTS", str(tmp_path / "only-here"))
    pid = _project(client, "REALA")
    r = client.post(f"/api/projects/{pid}/connectors/folder", json={"path": str(tmp_path)})
    assert r.status_code == 403 and r.json()["error"]["code"] == "outside_allowed_roots"


def test_repository_sync_is_observed_idempotent_and_follows_changes(client, repo):
    pid = _project(client, "REALB")
    r = client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo)})
    assert r.status_code == 200, r.text
    rep = r.json()
    assert rep["components"]["created"] == 3 and rep["tests"]["created"] == 2
    assert rep["schema"]["tables"] == 3, rep["schema"]  # notes, tags, notes_fts (fts internals left out)
    assert rep["docs"]["imported"] == 2 and len(rep["commit"]) == 40
    objs = {o["stable_id"]: o for o in client.get(f"/api/projects/{pid}/graph").json()["objects"]}
    svc = {o["title"]: o for o in objs.values() if o["type_key"] == "service"}
    assert svc["SampleStore"]["design_state"] == "observed"
    assert svc["SampleStore"]["attributes"]["responsibility"] == "Stores notes in SQLite for the sample app."
    assert svc["composer"]["attributes"]["responsibility"] == "Write into your private workspace."
    assert svc["SampleStore"]["attributes"]["interface"] == "Store"
    cols = {o["title"] for o in objs.values() if o["type_key"] == "db_column"}
    assert {"notes.pinned", "tags.name"} <= cols, "v2 replayed after v1 even though it comes first in the file"
    # a person's wording survives the next sync
    s = svc["SampleStore"]
    client.patch(f"/api/objects/{s['id']}", json={"expected_version": s["lock_version"], "attributes": {"responsibility": "Owns all note storage."}})
    again = client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo)}).json()
    assert again["components"] == {"created": 0, "updated": 0, "unchanged": 3, "retired": 0} and again["tests"] == {"created": 0, "updated": 0, "unchanged": 2, "retired": 0}
    assert again["schema"]["snapshot"] == "unchanged" and again["docs"]["imported"] == 0
    assert client.get(f"/api/objects/{s['id']}").json()["attributes"]["responsibility"] == "Owns all note storage."
    # the code changes: a test goes, a doc goes, a doc changes
    st = repo / "Sources" / "SampleSelfTest" / "main.swift"
    st.write_text(st.read_text().split('test("tags')[0])
    (repo / "docs" / "API.md").unlink()
    (repo / "README.md").write_text("# Sample\n\nA browser pairs once with a single-use code shown by the app.\n")
    third = client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo)}).json()
    assert third["tests"]["retired"] == 1 and third["docs"]["deleted"] == 1 and third["docs"]["revised"] == 1
    ask = client.post(f"/api/projects/{pid}/ask", json={"query": "How does a browser pair?"}).json()
    assert ask["answer"]["status"] == "answered" and ask["passages"][0]["text"].startswith("A browser pairs once")


def test_real_test_run_updates_tests(client, repo):
    pid = _project(client, "REALC")
    client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo), "docs": False})
    commit = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    out = '✓ notes save and load\n✗ line 9: unique\n✗ tags are unique, even with "quotes"\n✓ something removed\n\n3 checks passed, 1 failed\n'
    r = client.post(f"/api/projects/{pid}/test-runs", json={"output": out, "commit": commit}).json()
    assert {u["outcome"] for u in r["updated"]} == {"passed", "failed"} and r["unknown"] == ["something removed"]
    tests = [o for o in client.get(f"/api/projects/{pid}/graph").json()["objects"] if o["type_key"] == "test"]
    lr = {t["title"]: t["attributes"]["last_run"] for t in tests}
    assert lr["notes save and load"]["outcome"] == "passed" and lr["notes save and load"]["commit"] == commit
    assert client.post(f"/api/projects/{pid}/test-runs", json={"output": "nothing", "commit": commit}).status_code == 422


def test_mcp_proposals_are_drafts_and_read_only_by_default(client, repo):
    from ontology_explorer import core
    from ontology_explorer.db import tx
    from ontology_explorer.lab import mcp
    from ontology_explorer.admin import grant
    pid = _project(client, "REALD")
    client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo)})
    grant("ventures", "claude-agent", "editor")
    with tx() as conn:
        who = core.get_actor(conn, "claude-agent")
        assert conn.exec_driver_sql("select kind from app_user where handle=%(h)s", {"h": "claude-agent"}).scalar() == "service"
        names = [t["name"] for t in mcp.handle(lambda: tx(), "claude-agent", {"id": 1, "method": "tools/list"})["result"]["tools"]]
        assert "propose_object" not in names
        with pytest.raises(core.ApiError):
            mcp.call_tool(conn, who, "propose_object", {"project": "REALD", "type": "requirement", "title": "x", "rationale": "because of y"})
        found = mcp.call_tool(conn, who, "find", {"project": "REALD", "type": "service"})["results"]
        assert {f["title"] for f in found} >= {"SampleStore", "composer"}
        src = mcp.call_tool(conn, who, "find", {"project": "REALD", "text": "README"})["results"]
        r = mcp.call_tool(conn, who, "propose_object", {"project": "REALD", "type": "requirement", "title": "Pair once with a code",
                          "attributes": {"statement": "A browser pairs once.", "kind": "functional"},
                          "rationale": "The README says so.", "based_on": [s["id"] for s in src if s["type"] == "source"][:1]}, write=True)
        assert r["status"] == "proposed" and r["based_on"]
        with pytest.raises(core.ApiError):
            mcp.call_tool(conn, who, "propose_object", {"project": "REALD", "type": "policy", "title": "x", "rationale": "because of y"}, write=True)
        svc = [f for f in found if f["title"] == "SampleStore"][0]
        lk = mcp.call_tool(conn, who, "propose_link", {"project": "REALD", "source": svc["id"], "type": "implements",
                           "target": r["proposed"], "rationale": "Stores what pairing needs."}, write=True)
        assert lk["confidence"] == "inferred"
    o = [x for x in client.get(f"/api/projects/{pid}/graph").json()["objects"] if x["stable_id"] == r["proposed"]][0]
    assert o["status"] == "proposed" and o["updated_by"] == "claude-agent"


def _cortex_db(path):
    """A database with CORTEX's schema (replayed from the real migrations' shape) and three test pieces."""
    import sqlite3
    c = sqlite3.connect(path)
    c.executescript("""
    CREATE TABLE records (id TEXT PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL DEFAULT '', priority INTEGER NOT NULL DEFAULT 0, due_date REAL, fields TEXT NOT NULL DEFAULT '{}',
      pinned INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, updated_at REAL NOT NULL);
    CREATE TABLE links (id TEXT PRIMARY KEY, from_id TEXT NOT NULL, to_id TEXT NOT NULL, relation TEXT NOT NULL, created_at REAL NOT NULL);
    CREATE TABLE publications (record_id TEXT PRIMARY KEY, approved_revision TEXT, approved_at REAL, revision_number INTEGER NOT NULL DEFAULT 0,
      published_revision TEXT, published_at REAL, public_url TEXT, first_published_at REAL, pending_key TEXT, pending_sha TEXT,
      pending_revision INTEGER, pending_since REAL);
    CREATE TABLE publication_receipts (receipt_id TEXT PRIMARY KEY, record_id TEXT NOT NULL, article_id TEXT NOT NULL, revision INTEGER NOT NULL,
      payload_sha256 TEXT NOT NULL, status TEXT NOT NULL, url TEXT NOT NULL DEFAULT '', received_at TEXT NOT NULL DEFAULT '',
      persisted INTEGER NOT NULL DEFAULT 0, via TEXT NOT NULL DEFAULT '', confirmed_at REAL NOT NULL);
    CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    INSERT INTO settings VALUES ('composer.port', '4311');
    INSERT INTO records VALUES ('m1','manuscript','Draft piece','one two three','Draft',0,NULL,'{}',0,1766000000,1766000100);
    INSERT INTO records VALUES ('m2','manuscript','Live piece','words here','Published',0,NULL,'{}',0,1766000000,1766000200);
    INSERT INTO records VALUES ('m3','manuscript','Sent piece','x','Approved',0,NULL,'{}',0,1766000000,1766000300);
    INSERT INTO records VALUES ('s1','source','A book','','',0,NULL,'{}',0,1766000000,1766000000);
    INSERT INTO records VALUES ('i1','idea','The seed','','',0,NULL,'{}',0,1766000000,1766000000);
    INSERT INTO links VALUES ('l1','m1','s1','cites',1766000000);
    INSERT INTO links VALUES ('l2','m1','i1','derivesFrom',1766000000);
    INSERT INTO publications(record_id, approved_at, revision_number, published_at, public_url) VALUES ('m2',1766000150,1,1766000160,'https://example.invalid/a');
    INSERT INTO publication_receipts VALUES ('r1','m2','a1',1,'h','published','https://example.invalid/a','',1,'webhook',1766000170);
    INSERT INTO publications(record_id, approved_at, revision_number, pending_key) VALUES ('m3',1766000250,1,'k');
    """)
    c.commit()
    c.close()


def test_writing_reads_cortex_read_only(client, tmp_path, monkeypatch):
    db = tmp_path / "cortex.sqlite"
    _cortex_db(db)
    before = db.read_bytes()
    monkeypatch.setenv("CORTEX_DB", str(db))
    assert client.get("/api/writing").json()["enabled"] is False, "writing stays out unless switched on"
    monkeypatch.setenv("EXPLORER_WRITING", "on")
    d = client.get("/api/writing").json()
    assert d["connected"] and d["composer"] == "http://127.0.0.1:4311/composer/"
    by = {p["id"]: p for p in d["pieces"]}
    assert by["m1"]["stage"] == "Drafting" and by["m1"]["words"] == 3
    assert [s["title"] for s in by["m1"]["sources"]] == ["A book"] and [i["title"] for i in by["m1"]["ideas"]] == ["The seed"]
    assert by["m1"]["composer_url"].endswith("#open=m1")
    assert by["m2"]["stage"] == "Live" and by["m2"]["public_url"] == "https://example.invalid/a"
    assert by["m3"]["stage"] == "Awaiting confirmation"
    assert db.read_bytes() == before, "the CORTEX database is never written"
    assert client.get("/api/writing", headers={"X-Explorer-Actor": "dps-ops"}).status_code == 403
    monkeypatch.setenv("CORTEX_DB", str(tmp_path / "missing.sqlite"))
    assert client.get("/api/writing").json()["connected"] is False
