"""Model integrity, permissions, revisions and concurrency."""
import psycopg
import pytest
from sqlalchemy import text

from conftest import obj


def isolated_ids(auditor):
    home = auditor.get("/api/home").json()
    ws = next(w for w in home["workspaces"] if w["slug"] == "example-isolated-client")
    p = ws["projects"][0]
    g = auditor.get(f"/api/projects/{p['id']}/graph").json()
    return ws, p, {o["stable_id"]: o["id"] for o in g["objects"]}


def test_seed_shape(client, cmp):
    ids = cmp["ids"]
    for sid in ["FEAT-001", "STORY-001", "REQ-001", "REQ-005", "AC-001", "TEST-001", "COL-003", "TBL-001", "RQ-001"]:
        assert sid in ids
    rq = obj(client, ids["RQ-001"])
    assert rq["attributes"]["illustrative"] is True and rq["attributes"]["citations"] == []


def test_denied_cross_workspace_read_and_search(client, auditor, cmp):
    ws, p, ids = isolated_ids(auditor)
    assert client.get(f"/api/projects/{p['id']}/graph").status_code == 403
    r = client.get(f"/api/objects/{ids['REQ-001']}")
    assert r.status_code == 403 and r.json()["error"]["code"] == "access_denied"
    assert "Confidential" not in r.text and "supplier" not in r.text.lower()
    assert client.get("/api/search?q=confidential").json()["results"] == []
    assert client.get(f"/api/objects/{ids['REQ-001']}/impact").status_code == 403
    assert client.get(f"/api/workspaces/{ws['id']}/catalog").status_code == 403
    # and the auditor cannot see Ramon's example either
    assert auditor.get(f"/api/objects/{cmp['ids']['REQ-001']}").status_code == 403


def test_cross_workspace_link_refused(client, auditor, cmp):
    _, _, iso = isolated_ids(auditor)
    r = client.post("/api/links", json={"type_key": "affects", "source_id": cmp["ids"]["REQ-002"], "target_id": iso["PRC-001"]})
    assert r.status_code == 422 and r.json()["error"]["code"] == "cross_workspace_reference"


def test_link_validation(client, cmp):
    ids = cmp["ids"]
    bad = client.post("/api/links", json={"type_key": "verifies", "source_id": ids["REQ-001"], "target_id": ids["AC-001"]})
    assert bad.status_code == 422 and bad.json()["error"]["code"] == "link_not_permitted"
    dup = client.post("/api/links", json={"type_key": "demonstrates", "source_id": ids["AC-001"], "target_id": ids["REQ-001"]})
    assert dup.status_code == 409 and dup.json()["error"]["code"] == "duplicate_link"
    self_ = client.post("/api/links", json={"type_key": "depends_on", "source_id": ids["REQ-001"], "target_id": ids["REQ-001"]})
    assert self_.status_code == 422


def test_dependency_cycle_is_shown(client, cmp):
    ids = cmp["ids"]
    # seed has REQ-003 depends_on REQ-005; closing the loop is allowed but reported
    r = client.post("/api/links", json={"type_key": "depends_on", "source_id": ids["REQ-005"], "target_id": ids["REQ-003"]})
    assert r.status_code == 200
    assert r.json()["warnings"] and "cycle" in r.json()["warnings"][0]["code"]
    g = client.get(f"/api/projects/{cmp['project']['id']}/graph").json()
    assert any("REQ-003" in c and "REQ-005" in c for c in g["cycles"])
    assert client.delete(f"/api/links/{r.json()['id']}").status_code == 200
    g = client.get(f"/api/projects/{cmp['project']['id']}/graph").json()
    assert g["cycles"] == []


def test_attribute_validation(client, cmp):
    r = client.post(f"/api/projects/{cmp['project']['id']}/objects",
                    json={"type_key": "requirement", "title": "x", "attributes": {"priority": "urgent"}})
    assert r.status_code == 422 and r.json()["error"]["code"] == "invalid_attributes"
    r = client.post(f"/api/projects/{cmp['project']['id']}/objects",
                    json={"type_key": "requirement", "title": "x", "attributes": {"not_a_field": 1}})
    assert r.status_code == 422


def test_edit_conflict_detected(client, cmp):
    oid = cmp["ids"]["DEC-001"]
    v = obj(client, oid)["lock_version"]
    assert client.patch(f"/api/objects/{oid}", json={"expected_version": v, "title": "Where does the research skill run first? (A)"}).status_code == 200
    stale = client.patch(f"/api/objects/{oid}", json={"expected_version": v, "title": "B overwrites"})
    assert stale.status_code == 409 and stale.json()["error"]["code"] == "edit_conflict"
    assert stale.json()["error"]["detail"]["current"]["title"].endswith("(A)")
    assert obj(client, oid)["title"].endswith("(A)")


def test_revisions_are_append_only(client, cmp):
    from ontology_explorer.db import engine
    with pytest.raises(Exception) as e:
        with engine().begin() as c:
            c.execute(text("update object_revision set title='tampered' where object_id=:o"), {"o": cmp["ids"]["REQ-001"]})
    assert "append-only" in str(e.value)


def test_moving_a_node_leaves_meaning_unchanged(client, cmp):
    oid = cmp["ids"]["REQ-004"]
    before = obj(client, oid)
    r = client.put(f"/api/projects/{cmp['project']['id']}/positions",
                   json={"view_key": "map", "positions": [{"object_id": oid, "x": 999, "y": 999}]})
    assert r.json()["saved"] == 1
    after = obj(client, oid)
    assert (after["revision_no"], after["lock_version"], after["attributes"]) == (before["revision_no"], before["lock_version"], before["attributes"])


def test_viewer_role_cannot_write(client, cmp):
    from ontology_explorer.db import engine
    with engine().begin() as c:
        c.execute(text("insert into app_user(handle, display_name) values ('viewer1','Viewer') on conflict do nothing"))
        c.execute(text("""insert into membership(workspace_id, user_id, role) select :w, id, 'viewer' from app_user where handle='viewer1'
                          on conflict do nothing"""), {"w": cmp["ws"]["id"]})
    from fastapi.testclient import TestClient
    from ontology_explorer.app import app
    with TestClient(app) as v:
        v.headers["X-Explorer-Actor"] = "viewer1"
        assert v.get(f"/api/objects/{cmp['ids']['REQ-001']}").status_code == 200
        r = v.patch(f"/api/objects/{cmp['ids']['REQ-001']}", json={"expected_version": 1, "title": "nope"})
        assert r.status_code == 403 and r.json()["error"]["code"] == "read_only"


def test_impact_from_column(client, cmp):
    imp = client.get(f"/api/objects/{cmp['ids']['COL-003']}/impact").json()
    by = {i["stable_id"]: i for i in imp["affected"]}
    assert by["REQ-001"]["direct"] and by["REQ-001"]["confirmed"]
    assert by["SVC-005"]["direct"] and by["SVC-005"]["confirmed"]
    assert not by["SVC-003"]["confirmed"]  # inferred read
    assert by["TEST-001"]["path"][-1]["type"] == "verifies"
    assert imp["unknowns"]


def test_search_by_logical_column_name(client, cmp):
    res = client.get("/api/search?q=source_revision").json()["results"]
    assert any(r["stable_id"] == "COL-003" for r in res)


def test_composer_selection_is_idempotent(client, cmp):
    payload = {"schema": "composer.selection/v1", "workspace": "w-1", "manuscript_id": "m-42", "revision": 7,
               "selection": {"start": 10, "end": 40, "text": "A passage chosen in Composer."}}
    a = client.post(f"/api/projects/{cmp['project']['id']}/composer/selection", json=payload).json()
    b = client.post(f"/api/projects/{cmp['project']['id']}/composer/selection", json=payload).json()
    assert a["created"] and not b["created"] and a["object"]["id"] == b["object"]["id"]
    d = obj(client, a["object"]["id"])
    assert d["source_refs"][0]["version"] == "7" and d["attributes"]["passage"].startswith("A passage")
    bad = client.post(f"/api/projects/{cmp['project']['id']}/composer/selection", json={**payload, "schema": "other"})
    assert bad.status_code == 422
