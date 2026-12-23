"""Schema catalogue: read-only inspection, snapshots, comparison, SQLite adapter, safety rules."""
import os

import psycopg
import pytest


def sources(client, cmp):
    return {s["name"]: s for s in client.get(f"/api/workspaces/{cmp['ws']['id']}/catalog").json()["sources"]}


def test_seeded_snapshots(client, cmp):
    s = sources(client, cmp)
    sb = s["Composer sandbox (disposable)"]
    assert [x["origin"] for x in sb["snapshots"]] == ["observed", "synthetic"]
    ex = s["Explorer (this application)"]
    snap = client.get(f"/api/catalog/snapshots/{ex['snapshots'][0]['id']}").json()
    tables = {t["name"] for sch in snap["content"]["schemas"] for t in sch["tables"]}
    assert {"design_object", "design_link", "baseline", "evidence"} <= tables
    assert snap["migration_ref"].startswith("alembic:0003")
    assert "row_counts" in snap["coverage"]


def test_compare_flags_removed_column_rename_and_type_change(client, cmp):
    sb = sources(client, cmp)["Composer sandbox (disposable)"]["snapshots"]
    c = client.get(f"/api/catalog/compare?a={sb[0]['id']}&b={sb[1]['id']}").json()
    by = {(x["change"], x["logical_id"].split(".")[-1]): x for x in c["changes"]}
    removed = by[("column_removed", "source_revision")]
    assert removed["classification"] == "synthetic"
    assert removed["possible_rename_to"].endswith(".source_rev") and removed["review_needed"]
    assert removed["design_object"]["stable_id"] == "COL-003"
    assert "REQ-001" in [r["stable_id"] for r in removed["affected_requirements"]]
    assert by[("type_changed", "request_id")]["new_type"] == "uuid"
    assert ("column_added", "reviewed_at") in by
    prop = client.get(f"/api/catalog/proposal?a={sb[0]['id']}&b={sb[1]['id']}").json()["markdown"]
    assert "never runs DDL" in prop and "-- review: alter table composer.research_proposals drop column source_revision;" in prop


def test_reinspection_is_an_observed_change_free_snapshot(client, cmp):
    sb = sources(client, cmp)["Composer sandbox (disposable)"]
    new = client.post(f"/api/catalog/sources/{sb['id']}/inspect", json={"label": "again"}).json()
    c = client.get(f"/api/catalog/compare?a={sb['snapshots'][0]['id']}&b={new['id']}").json()
    assert c["changes"] == [] and new["content_sha256"] == sb["snapshots"][0]["content_sha256"]


def test_catalogue_role_cannot_write_or_read_rows():
    dsn = os.environ["EXPLORER_SANDBOX_DSN"]
    with psycopg.connect(dsn) as c:
        with pytest.raises(psycopg.errors.InsufficientPrivilege):
            c.execute("create table composer.evil(id int)")
    with psycopg.connect(dsn) as c:
        with pytest.raises(psycopg.errors.InsufficientPrivilege):
            c.execute("select * from composer.research_proposals").fetchall()


def test_raw_credentials_refused(client, cmp):
    r = client.post(f"/api/workspaces/{cmp['ws']['id']}/catalog/sources",
                    json={"name": "x", "engine": "postgresql", "database_name": "x", "dsn": "postgresql://u:p@h/db"})
    assert r.status_code == 422 and r.json()["error"]["code"] == "raw_credentials_refused"


def test_sqlite_adapter_on_disposable_file(client, cmp):
    s = sources(client, cmp)["CORTEX-like SQLite fixture"]
    snap = client.post(f"/api/catalog/sources/{s['id']}/inspect", json={"label": "fixture"}).json()
    full = client.get(f"/api/catalog/snapshots/{snap['id']}").json()
    t = {t["name"]: t for t in full["content"]["schemas"][0]["tables"]}
    assert t["records"]["primary_key"] == ["id"]
    assert t["links"]["foreign_keys"][0]["ref_table"] == "records"
    assert full["coverage"]["check_constraints"].startswith("unknown")


def test_import_snapshot_and_intended(client, cmp):
    s = sources(client, cmp)["Composer sandbox (disposable)"]
    bad = client.post(f"/api/catalog/sources/{s['id']}/import?label=bad", json={"tables": []})
    assert bad.status_code == 422
    ok = client.post(f"/api/catalog/sources/{s['id']}/import?label=offline", json={"schemas": [{"name": "composer", "tables": [
        {"name": "research_proposals", "columns": [{"name": "id", "type": "uuid", "nullable": False}]}]}]})
    assert ok.status_code == 200 and ok.json()["origin"] == "imported"
    it = client.post(f"/api/catalog/sources/{s['id']}/intended", json={"label": "intended", "project_id": cmp["project"]["id"]}).json()
    obs = s["snapshots"][0]
    c = client.get(f"/api/catalog/compare?a={it['id']}&b={obs['id']}").json()
    assert all(x["classification"] == "planned_change" for x in c["changes"])
    assert not any(x["change"] == "column_removed" for x in c["changes"])  # every intended column exists
