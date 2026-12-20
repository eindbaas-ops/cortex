"""Approval, deterministic export, diff, evidence import and the GitHub request preview, in order."""
import importlib.util
import json
from pathlib import Path

import jsonschema
import pytest
from sqlalchemy import text

from conftest import obj

SCHEMAS = Path(__file__).resolve().parents[2] / "schemas"
STATE: dict = {}


def test_readiness_blocks_requirement_without_criterion(client, cmp):
    pid = cmp["project"]["id"]
    r = client.post(f"/api/projects/{pid}/objects", json={"type_key": "requirement", "title": "Untested wish",
                    "attributes": {"statement": "Something."}, "link": {"type_key": "part_of", "to": cmp["ids"]["FEAT-001"]}}).json()
    rd = client.get(f"/api/features/{cmp['ids']['FEAT-001']}/readiness").json()
    assert any("no acceptance criterion" in p for p in rd["problems"])
    a = client.post(f"/api/features/{cmp['ids']['FEAT-001']}/approve", json={"reason": "x", "expected_fingerprint": rd["scope_fingerprint"]})
    assert a.status_code == 422 and a.json()["error"]["code"] == "not_ready"
    o = r["object"]
    assert client.post(f"/api/objects/{o['id']}/retire", json={"expected_version": o["lock_version"]}).status_code == 200


def test_approval_refuses_a_stale_review(client, cmp):
    rd = client.get(f"/api/features/{cmp['ids']['FEAT-001']}/readiness").json()
    a = client.post(f"/api/features/{cmp['ids']['FEAT-001']}/approve", json={"reason": "x", "expected_fingerprint": "0" * 64})
    assert a.status_code == 409 and a.json()["error"]["code"] == "scope_changed"
    assert not rd["problems"]


def test_approve_v1_and_export(client, cmp):
    rd = client.get(f"/api/features/{cmp['ids']['FEAT-001']}/readiness").json()
    b = client.post(f"/api/features/{cmp['ids']['FEAT-001']}/approve",
                    json={"reason": "First complete scope", "expected_fingerprint": rd["scope_fingerprint"]})
    assert b.status_code == 200, b.text
    b = b.json()
    STATE["v1"] = b
    assert b["version_no"] == 1 and b["approved_by"] == "ramon"
    ex = client.get(f"/api/baselines/{b['id']}/export").json()
    assert ex["reproduced"] and ex["schema_errors"] == []
    spec = json.loads(ex["json"])
    jsonschema.validate(spec, json.loads((SCHEMAS / "approved-spec.v1.schema.json").read_text()))
    reqs = {r["id"]: r for r in spec["requirements"]}
    assert set(reqs) == {"REQ-001", "REQ-002", "REQ-003", "REQ-004", "REQ-005"}
    assert reqs["REQ-001"]["data"] == ["COL-003", "COL-007"]
    assert reqs["REQ-001"]["acceptance_criteria"][0]["expected_tests"] == ["TEST-001"]
    assert any(u["object"] == "DEC-001" for u in spec["unresolved_questions"])
    assert spec["target"]["base_revision"] is None and spec["target"]["base_revision_unverified"] == "41d92fa"
    assert "not authority to execute" in spec["permitted_scope"]["authority"]
    assert next(q for q in spec["research"])["citations"] == []
    # byte-for-byte reproducible from the same version, in both formats
    j1 = client.get(f"/api/baselines/{b['id']}/export?format=json").text
    j2 = client.get(f"/api/baselines/{b['id']}/export?format=json").text
    m1 = client.get(f"/api/baselines/{b['id']}/export?format=md").text
    m2 = client.get(f"/api/baselines/{b['id']}/export?format=md").text
    assert j1 == j2 == ex["json"] and m1 == m2 and "REQ-001" in m1
    STATE["json_v1"], STATE["md_v1"] = j1, m1


def test_unchanged_spec_cannot_be_reapproved(client, cmp):
    rd = client.get(f"/api/features/{cmp['ids']['FEAT-001']}/readiness").json()
    assert rd["unchanged_since_latest"]
    a = client.post(f"/api/features/{cmp['ids']['FEAT-001']}/approve", json={"reason": "again", "expected_fingerprint": rd["scope_fingerprint"]})
    assert a.status_code == 409 and a.json()["error"]["code"] == "unchanged"


def test_baseline_is_immutable(client):
    from ontology_explorer.db import engine
    with pytest.raises(Exception):
        with engine().begin() as c:
            c.execute(text("update baseline set reason='tampered' where id=:b"), {"b": STATE["v1"]["id"]})
    with pytest.raises(Exception):
        with engine().begin() as c:
            c.execute(text("delete from baseline_object where baseline_id=:b"), {"b": STATE["v1"]["id"]})


def test_evidence_import_is_idempotent_and_attributed(client, cmp):
    b = STATE["v1"]
    payload = {"$schema": "explorer.evidence/v1", "baseline_id": b["id"], "repository": "eindbaas-ops/cortex", "commit": "abc1234",
               "review_status": "unreviewed", "simulated": True, "source_label": "test",
               "results": [{"criterion_id": f"AC-00{i}", "requirement_id": f"REQ-00{i}", "outcome": "passed",
                            "tests": [{"name": f"t{i}", "outcome": "passed", "test_id": f"TEST-00{i}"}]} for i in range(1, 6)]}
    r1 = client.post("/api/evidence/import", json=payload).json()
    r2 = client.post("/api/evidence/import", json=payload).json()
    assert (r1["created"], r1["unchanged"]) == (5, 0)
    assert (r2["created"], r2["unchanged"]) == (0, 5)
    e = obj(client, cmp["ids"]["AC-001"])["evidence"]
    assert len(e) == 1 and e[0]["baseline_version"] == 1 and e[0]["simulated"] and e[0]["review_status"] == "unreviewed"


def test_evidence_rejects_unknown_and_mismatched_ids(client):
    b = STATE["v1"]
    base = {"$schema": "explorer.evidence/v1", "baseline_id": b["id"], "repository": "r", "commit": "def5678",
            "review_status": "unreviewed", "simulated": False}
    unknown = client.post("/api/evidence/import", json={**base, "results": [
        {"criterion_id": "AC-001", "requirement_id": "REQ-001", "outcome": "passed", "tests": [{"name": "ok", "outcome": "passed"}]},
        {"criterion_id": "AC-999", "requirement_id": "REQ-001", "outcome": "passed", "tests": [{"name": "x", "outcome": "passed"}]}]})
    assert unknown.status_code == 422 and unknown.json()["error"]["code"] == "evidence_rejected"
    mismatch = client.post("/api/evidence/import", json={**base, "results": [
        {"criterion_id": "AC-001", "requirement_id": "REQ-002", "outcome": "passed", "tests": [{"name": "x", "outcome": "passed"}]}]})
    assert mismatch.status_code == 422
    malformed = client.post("/api/evidence/import", json={**base, "results": []})
    assert malformed.status_code == 422
    # nothing from the rejected batches was written (the valid first row included)
    from ontology_explorer.db import engine
    with engine().begin() as c:
        assert c.execute(text("select count(*) from evidence where commit_sha='def5678'")).scalar() == 0


def test_edit_after_approval_creates_draft_diff_and_stales_evidence(client, cmp):
    oid = cmp["ids"]["REQ-001"]
    o = obj(client, oid)
    new = o["attributes"]["statement"] + " A newer revision shows a stale-source warning."
    assert client.patch(f"/api/objects/{oid}", json={"expected_version": o["lock_version"], "attributes": {"statement": new}}).status_code == 200
    d = client.get(f"/api/baselines/{STATE['v1']['id']}/diff").json()
    ch = [x for x in d["objects"] if x["stable_id"] == "REQ-001"]
    assert ch and ch[0]["change"] == "changed" and ch[0]["fields"][0]["field"] == "statement"
    assert any(e["requirement_stable_id"] == "REQ-001" for e in d["evidence_made_stale"])
    # version 1 is untouched
    assert client.get(f"/api/baselines/{STATE['v1']['id']}/export?format=json").text == STATE["json_v1"]
    cov = client.get(f"/api/projects/{cmp['project']['id']}/coverage").json()
    r1 = next(r for r in cov["requirements"] if r["stable_id"] == "REQ-001")
    r2 = next(r for r in cov["requirements"] if r["stable_id"] == "REQ-002")
    assert r1["criteria"][0]["coverage"] == "stale" and r2["criteria"][0]["coverage"] == "simulated_pass"


def test_approve_v2_supersedes_v1(client, cmp):
    rd = client.get(f"/api/features/{cmp['ids']['FEAT-001']}/readiness").json()
    b2 = client.post(f"/api/features/{cmp['ids']['FEAT-001']}/approve",
                     json={"reason": "Stale-source warning made explicit", "expected_fingerprint": rd["scope_fingerprint"]}).json()
    assert b2["version_no"] == 2 and b2["supersedes_id"] == STATE["v1"]["id"]
    spec2 = json.loads(client.get(f"/api/baselines/{b2['id']}/export?format=json").text)
    assert spec2["baseline"]["supersedes"] == STATE["v1"]["id"]
    assert client.get(f"/api/baselines/{STATE['v1']['id']}/export?format=json").text == STATE["json_v1"]
    assert client.get(f"/api/baselines/{STATE['v1']['id']}/diff?against={b2['id']}").json()["summary"]["changed"] == 1


def test_github_preview_shows_missing_fields_and_matches_intake_parser(client):
    g = client.get(f"/api/baselines/{STATE['v1']['id']}/github-preview").json()
    assert g["created_external_issue"] is False
    assert g["missing_fields"] == ["Estimated frequency of use", "Estimated time or cost savings"]
    assert g["labels"] == ["autarch:intake", "stage:submitted"]
    intake = Path("/home/user/autarch-engineering/tools/intake_sync.py")
    if not intake.exists():
        pytest.skip("autarch-engineering checkout not present")
    spec = importlib.util.spec_from_file_location("intake_sync", intake)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    # Our headings are exactly the importer's: filling the two missing fields makes it parse.
    body = g["body"]
    for f in g["missing_fields"]:
        body = body.replace(f"### {f}\n\n_MISSING", f"### {f}\n\nWeekly (filled by a person)\n\n_was MISSING", 1)
    parsed = mod.parse_request(body)
    assert parsed["acceptance"].count("REQ-00") >= 5
    with pytest.raises(mod.InvalidRequest):
        mod.parse_request(g["body"].replace("_MISSING: not recorded in Explorer. Fill this in yourself; Explorer does not estimate it._", "TBD"))
