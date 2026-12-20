"""Context-engineering lab: the Delta case, retrieval, governance, ingestion and evaluation, end to end through the API."""
import pytest

from conftest import obj


@pytest.fixture(scope="module")
def delta(client):
    r = client.post("/api/lab/case/reset")
    assert r.status_code == 200, r.text
    case = client.get("/api/lab/case").json()
    pid = case["project_id"]
    g = client.get(f"/api/projects/{pid}/graph").json()
    return {"pid": pid, "ids": {o["stable_id"]: o["id"] for o in g["objects"]}}


def ask(client, pid, q, who, as_of=None):
    r = client.post(f"/api/projects/{pid}/ask", json={"query": q, "as_user": who, "as_of": as_of})
    assert r.status_code == 200, r.text
    return r.json()


def cited(res):
    return [c["source"] for c in res["answer"]["citations"]]


def test_spoedreparatie_wrong_then_corrected(client, delta):
    pid, ids = delta["pid"], delta["ids"]
    ev0 = client.post(f"/api/projects/{pid}/eval/runs", json={"label": "before"}).json()
    failing0 = {x["key"] for x in ev0["results"] if not x["retrieval_ok"]}
    assert {"Q02", "Q03", "Q12"} <= failing0, "the seeded case starts with the designed failures"
    assert ev0["metrics"]["unauthorised_disclosures"] == 0

    attempt = client.post(f"/api/projects/{pid}/exercises/first-session/start").json()
    before = ask(client, pid, "spoedreparatie", "dps-ops")
    assert cited(before)[:1] == ["SRC-002"], "before the fix the Dutch term finds only the old v2 PDF"
    assert "2,500" in before["answer"]["text"] or "2.500" in before["answer"]["text"]

    con = obj(client, ids["CON-001"])
    r = client.post(f"/api/concepts/{con['id']}/labels",
                    json={"label": "spoedreparatie", "lang": "nl", "kind": "synonym", "expected_version": con["lock_version"]})
    assert r.status_code == 200, r.text
    mid = ask(client, pid, "spoedreparatie", "dps-ops")
    assert mid["answer"]["status"] == "abstained" and mid["answer"]["reason"] == "conflicting_sources"

    s1, s2 = client.get(f"/api/sources/{ids['SRC-001']}").json(), client.get(f"/api/sources/{ids['SRC-002']}").json()
    assert client.patch(f"/api/sources/{s1['id']}", json={"expected_version": s1["lock_version"],
                        "attributes": {"authority": "authoritative"}, "reason": "Current version"}).status_code == 200
    assert client.patch(f"/api/sources/{s2['id']}", json={"expected_version": s2["lock_version"],
                        "attributes": {"lifecycle": "superseded", "authority": "superseded", "effective_to": "2026-08-31"},
                        "reason": "Replaced by v3"}).status_code == 200
    assert client.post("/api/links", json={"type_key": "supersedes", "source_id": s1["id"], "target_id": s2["id"],
                                           "reason": "v3 replaces v2"}).status_code == 200
    after = ask(client, pid, "spoedreparatie", "dps-ops")
    assert after["answer"]["status"] == "answered" and cited(after)[0] == "SRC-001"
    assert "5,000" in after["answer"]["text"]
    cmp = client.post(f"/api/projects/{pid}/comparisons",
                      json={"before_run_id": before["run_id"], "after_run_id": after["run_id"], "note": "fixed"}).json()
    assert cmp["before"]["sources"] == ["SRC-002"] and cmp["after"]["sources"] == ["SRC-001"]

    # the superseded version still answers for its own period
    old = ask(client, pid, "What is the property manager limit for an emergency repair?", "dps-ops", "2025-06-01")
    assert cited(old)[:1] == ["SRC-002"]

    chk = client.post(f"/api/attempts/{attempt['id']}/check").json()
    assert chk["passed"] == chk["total"], chk
    short = client.post(f"/api/attempts/{attempt['id']}/submit", json={"rationale": "too short"})
    assert short.status_code == 422
    sub = client.post(f"/api/attempts/{attempt['id']}/submit", json={"rationale": "SRC-001 is authoritative because its "
                      "history names v2 as replaced; v2 is superseded, not deleted, so 2025 questions still resolve."}).json()
    assert sub["status"] == "submitted"

    ev1 = client.post(f"/api/projects/{pid}/eval/runs", json={"label": "after"}).json()
    assert ev1["metrics"]["passed"] == ev1["metrics"]["questions"], [x for x in ev1["results"] if not x["retrieval_ok"]]
    assert ev1["metrics"]["unauthorised_disclosures"] == 0 and ev1["metrics"]["forbidden_citations"] == 0
    cmpe = client.get(f"/api/eval/compare?a={ev0['id']}&b={ev1['id']}").json()
    assert set(cmpe["fixed"]) >= {"Q02", "Q03", "Q12"} and not cmpe["regressed"]


def test_role_filtering_and_abstention(client, delta):
    pid = delta["pid"]
    support = ask(client, pid, "What is FixIt's emergency call-out rate?", "dps-support")
    assert support["answer"]["status"] == "abstained" and "SRC-007" not in str(support)
    finance = ask(client, pid, "What is FixIt's emergency call-out rate?", "dps-finance")
    assert cited(finance) == ["SRC-007"] and "145" in finance["answer"]["text"]
    none = ask(client, pid, "Can a tenant hire their own locksmith and claim the cost back?", "dps-support")
    assert none["answer"]["status"] == "abstained" and none["answer"]["reason"] == "insufficient_evidence"
    amb = ask(client, pid, "Hoe behandel ik een melding?", "dps-support")
    assert any("ambiguous" in u for u in amb["answer"]["uncertainty"])


def test_only_owner_previews_other_identities(client, delta):
    from fastapi.testclient import TestClient
    from ontology_explorer.app import app
    with TestClient(app) as ops:
        ops.headers["X-Explorer-Actor"] = "dps-ops"
        r = ops.post(f"/api/projects/{delta['pid']}/ask", json={"query": "rates", "as_user": "dps-finance"})
        assert r.status_code == 403


def test_permission_probe_finds_no_leaks_and_revocation_is_immediate(client, delta):
    pid, ids = delta["pid"], delta["ids"]
    pr = client.post(f"/api/projects/{pid}/permission-probe").json()
    assert pr["checked"] > 100 and pr["leaks"] == 0, [r for r in pr["results"] if "leak" in r["surfaces"].values()]
    q = "What did the support agent tell the tenant about approving the plumber?"
    assert "SRC-004" in cited(ask(client, pid, q, "svc-support-agent"))
    grants = client.get(f"/api/sources/{ids['SRC-004']}").json()["grants"]
    assert any(g["handle"] == "svc-support-agent" and not g["revoked_at"] for g in grants)
    r = client.post(f"/api/objects/{ids['SRC-004']}/revoke", json={"handle": "svc-support-agent", "reason": "least privilege"})
    assert r.status_code == 200, r.text
    after = ask(client, pid, q, "svc-support-agent")
    assert "SRC-004" not in cited(after) and "approve the plumber straight away" not in str(after)


def test_ingestion_is_idempotent_and_denies_unmapped_permissions(client, delta):
    pid = delta["pid"]
    cons = {c["kind"]: c for c in client.get(f"/api/projects/{pid}/connectors").json()["connectors"]}
    drive = cons["drive"]["id"]
    pv = client.post(f"/api/connectors/{drive}/run", json={"mode": "preview"}).json()
    sy = client.post(f"/api/connectors/{drive}/run", json={"mode": "sync"}).json()
    assert {k: v for k, v in pv["stats"].items()} == {k: v for k, v in sy["stats"].items()}, "preview predicts sync"
    assert sy["stats"]["conflict"] == 1 and sy["stats"]["duplicate"] == 1
    assert any(l.get("code") == "permission_unmapped" for l in sy["log"])
    rp = client.post(f"/api/connectors/{drive}/run", json={"mode": "replay"}).json()
    assert rp["stats"]["imported"] == 0 and rp["stats"]["conflict"] == 0 and rp["stats"]["duplicate"] == 0
    slack = cons["slack"]["id"]
    client.post(f"/api/connectors/{slack}/faults", json={"faults": {}, "credential_state": "revoked"})
    rv = client.post(f"/api/connectors/{slack}/run", json={"mode": "sync"}).json()
    assert rv["stats"]["seen"] == 0 and rv["log"][0]["code"] == "invalid_auth"
    client.post(f"/api/connectors/{slack}/faults", json={"faults": {"rate_limit_hits": 2}, "credential_state": "valid"})
    rl = client.post(f"/api/connectors/{slack}/run", json={"mode": "replay"}).json()
    assert rl["stats"]["retried"] == 2
    w = {"source_system": "n8n", "external_id": "wh-1", "external_revision": "1", "title": "Webhook note",
         "passages": [{"heading": "Note", "body": "Emergency suppliers must show ID."}], "audience": "all-staff"}
    assert client.post(f"/api/projects/{pid}/ingest/webhook", json=w).json()["stats"]["imported"] == 1
    assert client.post(f"/api/projects/{pid}/ingest/webhook", json=w).json()["stats"]["unchanged"] == 1
    bad = client.post(f"/api/projects/{pid}/ingest/webhook", json={**w, "external_id": "wh-2", "passages": "<script>"}).json()
    assert bad["stats"]["failed"] == 1


def test_held_out_key_is_not_retrievable(client, delta):
    from fastapi.testclient import TestClient
    from ontology_explorer.app import app
    pid = delta["pid"]
    for q in ["On 1 June 2025 the 2024 procedure applied", "expected answer held out"]:
        r = ask(client, pid, q, "dps-ops")
        assert "lab_key" not in str(r) and "Q12" not in str(r)
    with TestClient(app) as ops:
        ops.headers["X-Explorer-Actor"] = "dps-ops"
        assert ops.get(f"/api/projects/{pid}/eval/questions").status_code == 403


def test_learning_record_cannot_approve_production_policy(client, delta):
    pid, ids = delta["pid"], delta["ids"]
    before = obj(client, ids["POL-001"])
    att = client.post(f"/api/projects/{pid}/exercises/07-governance/start").json()
    client.post(f"/api/attempts/{att['id']}/submit", json={"rationale": "Practice rationale long enough to submit: the matrix "
                "grants Finance and Legal appendix B and nobody else, and the agent identity only the call library."})
    rv = client.post(f"/api/attempts/{att['id']}/review", json={"scores": {}, "comment": "practice"}).json()
    assert rv["review"]["kind"] == "self_review" and "does not count" in rv["review"]["note"]
    after = obj(client, ids["POL-001"])
    assert after["revision_no"] == before["revision_no"] and after["attributes"] == before["attributes"]


def test_mcp_parity_matches_api(client, delta):
    r = client.post(f"/api/projects/{delta['pid']}/mcp/parity").json()
    assert r["passed"], [c for c in r["checks"] if not c["passed"]]


def test_composer_trace_reports_each_step(client, cmp):
    r = client.get(f"/api/projects/{cmp['project']['id']}/trace-chain/REQ-002").json()
    steps = {c["step"]: c["passed"] for c in r["checks"]}
    assert steps["test"] is True and steps["no_copies"] is True
    assert set(steps) == {"source", "data", "test", "spec", "no_copies"}


def test_transfer_scenario_without_hints(client, delta):
    ws = [w for w in client.get("/api/home").json()["workspaces"] if w["slug"] == "example-delta"][0]
    fob = [p for p in ws["projects"] if p["key"] == "FOB"][0]["id"]
    ex = client.get(f"/api/projects/{fob}/exercises").json()
    assert [e["key"] for e in ex["exercises"]] == ["transfer-fob"] and ex["exercises"][0]["hint_count"] == 0
    assert client.post(f"/api/projects/{fob}/exercises/first-session/start").status_code == 422, "exercises stay in their scenario"
    ev0 = client.post(f"/api/projects/{fob}/eval/runs", json={"label": "baseline"}).json()
    assert {x["key"] for x in ev0["results"] if not x["retrieval_ok"]} == {"T01", "T03", "T04"}
    before = ask(client, fob, "Wat kost een nieuwe druppel?", "svc-support-agent")
    assert cited(before) == ["SRC-002"] and "25" in before["answer"]["text"]
    ids = {o["stable_id"]: o["id"] for o in client.get(f"/api/projects/{fob}/graph").json()["objects"]}
    con = obj(client, ids["CON-001"])
    assert client.post(f"/api/concepts/{con['id']}/labels", json={"label": "druppel", "lang": "nl", "kind": "synonym",
                       "expected_version": con["lock_version"]}).status_code == 200
    s1, s2 = client.get(f"/api/sources/{ids['SRC-001']}").json(), client.get(f"/api/sources/{ids['SRC-002']}").json()
    client.patch(f"/api/sources/{s1['id']}", json={"expected_version": s1["lock_version"],
                 "attributes": {"authority": "authoritative"}, "reason": "Current version"})
    client.patch(f"/api/sources/{s2['id']}", json={"expected_version": s2["lock_version"], "reason": "Replaced by v2",
                 "attributes": {"lifecycle": "superseded", "authority": "superseded", "effective_to": "2026-06-30"}})
    client.post("/api/links", json={"type_key": "supersedes", "source_id": s1["id"], "target_id": s2["id"], "reason": "v2"})
    ev1 = client.post(f"/api/projects/{fob}/eval/runs", json={"label": "after"}).json()
    assert ev1["metrics"]["passed"] == ev1["metrics"]["questions"] == 10
    assert ev1["metrics"]["unauthorised_disclosures"] == 0 and ev1["metrics"]["forbidden_citations"] == 0
    att = client.post(f"/api/projects/{fob}/exercises/transfer-fob/start").json()
    chk = client.post(f"/api/attempts/{att['id']}/check").json()
    assert chk["passed"] == chk["total"], [c for c in chk["checks"] if not c["passed"]]
    case = client.get("/api/lab/case").json()
    assert case["project_id"] != fob, "the Delta case entry point still opens the primary project"


def test_hints_are_numbered_from_one(client, delta):
    pid = delta["pid"]
    att = client.post(f"/api/projects/{pid}/exercises/02-taxonomy/start").json()
    h1 = client.post(f"/api/attempts/{att['id']}/hint/1").json()
    assert h1["n"] == 1 and h1["text"].startswith("The cycle came from an old menu")
    assert client.post(f"/api/attempts/{att['id']}/hint/2").status_code == 200
    assert client.post(f"/api/attempts/{att['id']}/hint/3").status_code == 404
    assert [h["n"] for h in client.get(f"/api/attempts/{att['id']}").json()["hints"]] == [1, 2]
