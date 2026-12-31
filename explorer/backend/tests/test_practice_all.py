"""Every exercise can be finished through the routes the screens use, and only by doing the work.

The answers below exist so that the checks are proven reachable. They are test data, never seeded into a learner's case.
"""
import pytest

from conftest import obj

RATIONALE = ("I chose the approved procedure because its history names the version it replaces. Instead of deleting the old file I gave it an "
             "end date. One risk remains: the chat exception is still being repeated.")
TEXT = "Plain fictional text about the emergency repair rule, see SRC-001 §2 and SRC-004 §2."


@pytest.fixture(scope="module")
def lab(client):
    assert client.post("/api/lab/case/reset").status_code == 200
    pid = client.get("/api/lab/case").json()["project_id"]
    return Lab(client, pid)


class Lab:
    def __init__(self, client, pid):
        self.c, self.pid = client, pid

    @property
    def ids(self):
        return {o["stable_id"]: o["id"] for o in self.c.get(f"/api/projects/{self.pid}/graph").json()["objects"]}

    def ok(self, r):
        assert r.status_code == 200, r.text
        return r.json()

    def post(self, path, **body):
        return self.ok(self.c.post(path, json=body))

    def start(self, key):
        return self.post(f"/api/projects/{self.pid}/exercises/{key}/start")["id"]

    def failed(self, aid):
        return [f"{c['label']} ({c.get('detail')})" for c in self.post(f"/api/attempts/{aid}/check")["checks"] if not c["passed"]]

    def finish(self, aid):
        assert self.failed(aid) == []
        a = self.post(f"/api/attempts/{aid}/submit", rationale=RATIONALE)
        assert a["status"] == "submitted" and all(c["passed"] for c in a["checks"])
        return a

    def source(self, sid, reason="Practice", passages=None, **attrs):
        s = self.ok(self.c.get(f"/api/sources/{self.ids[sid]}"))
        body = {"expected_version": s["lock_version"], "attributes": attrs, "reason": reason}
        if passages:
            body["passages"] = passages
        return self.ok(self.c.patch(f"/api/sources/{s['id']}", json=body))

    def patch(self, sid, **attrs):
        o = obj(self.c, self.ids[sid])
        o = o.get("object", o)
        return self.ok(self.c.patch(f"/api/objects/{o['id']}", json={"expected_version": o["lock_version"], "attributes": attrs, "reason": "Practice"}))

    def link(self, a, t, b, **kw):
        return self.post("/api/links", type_key=t, source_id=self.ids[a], target_id=self.ids[b], reason="Practice", **kw)

    def links(self):
        return self.c.get(f"/api/projects/{self.pid}/graph").json()["links"]

    def unlink(self, a, t, b):
        i = self.ids
        l = next(x for x in self.links() if x["type_key"] == t and x["source_id"] == i[a] and x["target_id"] == i[b])
        assert self.c.request("DELETE", f"/api/links/{l['id']}", json={"reason": "Practice"}).status_code == 200

    def artefact(self, template, key, body=None, structured=None, **extra):
        r = self.post(f"/api/projects/{self.pid}/artefacts", template=template, title=template, exercise_key=key)
        sid = r.get("stable_id") or r["object"]["stable_id"]
        self.patch(sid, **({"body": body} if body is not None else {"structured": structured}), **extra)
        return sid

    def text(self, template, key, **over):
        heads = self.c.get("/api/templates").json()["text"][template]
        return self.artefact(template, key, body="\n\n".join(f"## {h}\n{over.get(h.split()[0], TEXT)}" for h in heads))

    def ask(self, q, who):
        return self.post(f"/api/projects/{self.pid}/ask", query=q, as_user=who)

    def evaluate(self, label):
        return self.post(f"/api/projects/{self.pid}/eval/runs", label=label)


def test_nothing_passes_before_the_work_is_done(lab):
    ex = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/exercises"))["exercises"]
    assert len(ex) == 13
    for e in ex:
        aid = lab.start(e["key"])
        assert lab.failed(aid), f"{e['key']} passes on the untouched case"


def test_first_session(lab):
    aid = lab.start("first-session")
    lab.evaluate("before")
    before = lab.ask("spoedreparatie", "dps-ops")
    con = obj(lab.c, lab.ids["CON-001"])
    lab.post(f"/api/concepts/{con['id']}/labels", label="spoedreparatie", lang="nl", kind="synonym", expected_version=con["lock_version"])
    lab.source("SRC-001", authority="authoritative")
    lab.source("SRC-002", lifecycle="superseded", authority="superseded", effective_to="2026-08-31")
    lab.link("SRC-001", "supersedes", "SRC-002")
    after = lab.ask("spoedreparatie", "dps-ops")
    lab.post(f"/api/projects/{lab.pid}/comparisons", before_run_id=before["run_id"], after_run_id=after["run_id"], note="fixed")
    lab.finish(aid)


def test_01_discovery_and_tree_test(lab):
    aid = lab.start("01-discovery")
    lab.text("discovery", "01-discovery", Sources="SRC-001, SRC-002, SRC-003, SRC-004, SRC-005, SRC-006")
    lab.artefact("nav_tree", "01-discovery", structured={"tree": [{"label": "Approve a repair", "children": [
        {"label": "What may I approve?", "target": "SRC-001"}, {"label": "Supplier rates", "target": "SRC-007"}]},
        {"label": "Help a tenant", "children": [{"label": "What is urgent?", "target": "SRC-008"}]}]})
    url = f"/api/projects/{lab.pid}/lab-events"
    bad = {"kind": "tree_test", "payload": {"tree": "task", "goals": [{"goal": "no path"}]}}
    assert lab.c.post(url, json=bad).status_code == 422, "a tree test without a recorded path is refused"
    goals = [{"goal": g, "target": t, "path": ["a", "b"], "completed": True, "wrong_turns": w, "seconds": 4.2}
             for g, t, w in (("limit", "SRC-001", 1), ("urgent", "SRC-008", 0), ("rates", "SRC-007", 0))]
    for tree in ("department", "task"):
        lab.post(url, kind="tree_test", payload={"tree": tree, "goals": goals, "wrong_turns": 99})
    ev = lab.ok(lab.c.get(url + "?kind=tree_test"))["events"][0]["payload"]
    assert ev["wrong_turns"] == 1 and ev["completed"] == 3, "totals come from the paths, not from the caller"
    lab.finish(aid)


def test_02_taxonomy(lab):
    aid = lab.start("02-taxonomy")
    lab.unlink("CON-004", "broader", "CON-002")
    v = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/vocabulary"))
    amb = v["issues"]["ambiguous_labels"][0]
    con = obj(lab.c, lab.ids[amb["concepts"][-1]])
    assert lab.c.request("DELETE", f"/api/concepts/{con['id']}/labels", params={
        "label": amb["label"], "lang": "nl", "expected_version": con["lock_version"]}).status_code == 200
    i = lab.ids
    lab.post("/api/concepts/merge", survivor_id=i["CON-001"], absorbed_id=i["CON-008"], reason="Same meaning")
    lab.patch("CON-040", top_concept=True)
    for case, target in (("CASE-001", "CON-001"), ("CASE-002", "CON-005"), ("CASE-003", "CON-006"), ("CASE-004", "CON-005")):
        lab.link(case, "classified_as", target)
    lab.finish(aid)


def test_03_ontology(lab):
    aid = lab.start("03-ontology")
    i = lab.ids
    r = lab.c.post("/api/links", json={"type_key": "located_in", "source_id": i["WO-001"], "target_id": i["SUP-001"], "reason": "try"})
    assert r.status_code == 422
    lab.post(f"/api/projects/{lab.pid}/lab-events", kind="invalid_edge", payload={"code": r.json()["error"]["code"]})
    lab.patch("WO-001", amount_eur=3200)
    l = next(x for x in lab.links() if x["confidence"] == "inferred" and x["source_id"] == i["WO-001"])
    lab.ok(lab.c.patch(f"/api/links/{l['id']}", json={"expected_version": l.get("lock_version", 1), "confidence": "confirmed", "reason": "Amount is under the limit"}))
    lab.link("POL-001", "governs", "WO-001")
    lab.finish(aid)


def test_04_metadata(lab):
    aid = lab.start("04-metadata")
    from ontology_explorer.lab.sources import REQUIRED_META
    lab.artefact("data_dictionary", "04-metadata", structured={"columns": ["field", "definition", "required", "allowed_values", "example"], "rows": [
        {"field": f, "definition": "What it means", "required": "yes", "allowed_values": "text", "example": "x"} for f in REQUIRED_META]})
    lab.text("metadata_template", "04-metadata")
    lab.source("SRC-005", lifecycle="archived", owner="Head of Operations")
    lab.source("SRC-003", owner="Head of Operations")
    lab.source("SRC-008", owner="Head of Customer Support")
    lab.source("SRC-006", review_date="2027-11-03", steward="Facilities coordinator")
    for c in ("CLM-001", "CLM-007"):
        lab.patch(c, verification="verified" if c == "CLM-001" else "disputed")
        lab.ok(lab.c.get(f"/api/claims/{lab.ids[c]}/trace"))
    lab.finish(aid)


def test_05_contribution_needs_a_recorded_review(lab):
    aid = lab.start("05-contribution")
    lab.text("style_guide", "05-contribution")
    lab.text("procedure", "05-contribution", Steps="1. Log the request.\n2. Take photos.\n3. Ask for approval.", Effective="2027-01-01")
    lab.text("announcement", "05-contribution")
    for t in ("policy", "decision_record", "faq", "incident_lesson"):
        lab.text(t, "05-contribution", Effective="2027-01-01")
    assert len(lab.failed(aid)) == 1, "only the editorial review is open"
    lab.post(f"/api/attempts/{aid}/submit", rationale=RATIONALE)
    a = lab.post(f"/api/attempts/{aid}/review", scores={"Clear for a new starter": 2}, comment="Shorten step 2")
    assert a["review"]["kind"] == "self_review" and all(c["passed"] for c in a["checks"])
    assert "self-review" in next(c for c in a["checks"] if c["id"] == "review")["detail"].lower(), "a self-review stays labelled as one"


def test_06_ingestion(lab):
    aid = lab.start("06-ingestion")
    cons = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/connectors"))["connectors"]
    fixtures = [c for c in cons if c["kind"] in ("slack", "gong", "drive", "notion")]
    lab.post(f"/api/connectors/{fixtures[0]['id']}/run", mode="preview")
    lab.post(f"/api/connectors/{fixtures[0]['id']}/faults", faults={}, credential_state="revoked")
    lab.c.post(f"/api/connectors/{fixtures[0]['id']}/run", json={"mode": "sync"})
    assert lab.c.post(f"/api/connectors/{fixtures[0]['id']}/faults", json={"credential_state": "ok"}).status_code == 422
    lab.post(f"/api/connectors/{fixtures[0]['id']}/faults", faults={"rate_limit_hits": 1}, credential_state="valid")
    for c in fixtures:
        if c["id"] != fixtures[0]["id"]:
            lab.post(f"/api/connectors/{c['id']}/faults", faults={}, credential_state="valid")
        lab.post(f"/api/connectors/{c['id']}/run", mode="sync")
        lab.post(f"/api/connectors/{c['id']}/run", mode="replay")
    for c in lab.ok(lab.c.get(f"/api/projects/{lab.pid}/connectors"))["connectors"]:
        for item in c.get("failed") or [x for x in c.get("items", []) if x["status"] == "failed"]:
            lab.post(f"/api/ingest-items/{item['id']}/skip", reason="Malformed at the sender; reported")
    lab.finish(aid)


def test_07_governance(lab):
    aid = lab.start("07-governance")
    lab.post(f"/api/objects/{lab.ids['SRC-004']}/revoke", handle="svc-support-agent", reason="Transcripts hold personal data")
    rev = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/access-review"))
    rows = [{"principal": m["handle"], "kind": m["kind"], "purpose": "Daily work", "restrictions": "none beyond this list", "exception_owner": "Security officer",
             "review_cadence": "quarterly", "allowed_sources": ", ".join(g["stable_id"] for g in rev["grants"] if g["handle"] == m["handle"]) or "public and internal only"}
            for m in rev["members"]]
    lab.artefact("access_matrix", "07-governance", structured={"columns": list(rows[0]), "rows": rows})
    lab.text("decision_record", "07-governance")
    assert lab.post(f"/api/projects/{lab.pid}/permission-probe")["leaks"] == 0
    lab.finish(aid)


def test_08_policy_change_reaches_answers(lab):
    q = "Can a property manager authorise an emergency repair for €3,200, and what supporting evidence is required?"
    old = {who: lab.ask(q, who) for who in ("dps-support", "svc-support-agent")}
    assert all("Yes. €3,200" in r["answer"]["text"] for r in old.values())
    lab.post(f"/api/runs/{old['dps-support']['run_id']}/save-answer")
    aid = lab.start("08-quality")
    lab.patch("CLM-003", verification="disputed")
    lab.text("decision_record", "08-quality")
    m = {x["key"]: x for x in lab.ok(lab.c.get(f"/api/projects/{lab.pid}/quality"))["measures"]}
    for r in m["missing_owner"]["records"]:  # what the connectors brought in has no owner yet
        lab.source(r["stable_id"], owner="Head of Operations")
    s = lab.ok(lab.c.get(f"/api/sources/{lab.ids['SRC-001']}"))
    ps = [{"locator": p["locator"], "heading": p["heading"], "body": p["body"].replace("5,000", "3,000"), "lang": p["lang"]} for p in next(iter(s["texts"].values()))]
    lab.source("SRC-001", reason="Limit lowered", passages=ps)
    ans = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/answers"))["answers"]
    assert ans[0]["status"] != "current", "a new revision flags the saved answer"
    rev = lab.ok(lab.c.get(f"/api/sources/{lab.ids['SRC-001']}"))["revision_no"]
    for c in ("CLM-001", "CLM-004", "CLM-006", "CLM-010"):
        lab.patch(c, source_revision=rev, **({"value": "3000"} if c == "CLM-001" else {}))
    half = lab.ask("spoedreparatie", "dps-support")["answer"]
    assert "5,000" not in half["text"] and any("CLM-001 was left out" in u for u in half["uncertainty"]), "old wording is never quoted"
    assert any("CLM-001" in f for f in lab.failed(aid))
    o = obj(lab.c, lab.ids["CLM-001"])
    lab.ok(lab.c.patch(f"/api/objects/{o['id']}", json={"expected_version": o["lock_version"], "reason": "Follow the passage",
           "title": "A property manager may authorise an emergency repair up to €3,000 including VAT."}))
    assert "€3,000" in lab.ask("spoedreparatie", "dps-support")["answer"]["text"]
    for who in old:
        assert "No. €3,200" in lab.ask(q, who)["answer"]["text"], who
    for a in ans:
        lab.post(f"/api/answers/{a['id']}/revalidate")
    lab.finish(aid)


def test_09_retrieval(lab):
    aid = lab.start("09-retrieval")
    lab.finish(aid)


def test_10_evaluation_needs_a_person(lab):
    aid = lab.start("10-evaluation")
    r = lab.evaluate("after")
    assert any("human" in f for f in lab.failed(aid))
    k = r["results"][0]["key"]
    asagent = lab.c.post(f"/api/eval/runs/{r['id']}/judge", json={"key": k, "verdict": "correct"}, headers={"X-Explorer-Actor": "svc-support-agent"})
    assert asagent.status_code == 403
    lab.post(f"/api/eval/runs/{r['id']}/judge", key=k, verdict="correct", note="Names the limit and the evidence")
    lab.finish(aid)


def test_11_enablement(lab):
    aid = lab.start("11-enablement")
    lab.artefact("onboarding_kit", "11-enablement", review_date="2027-03-01", body="\n\n".join(
        f"## {h}\nText" for h in lab.c.get("/api/templates").json()["text"]["onboarding_kit"]))
    url = f"/api/projects/{lab.pid}/onboarding"
    assert lab.c.post(url, json={"mode": "observed", "participant_code": "P-01"}).status_code == 422, "no consent, no observed session"
    lab.post(url, mode="solo_simulation", duration_s=600, completed=True, tasks=[{"task": "Find the current policy", "result": "alone", "minutes": 3}])
    assert lab.ok(lab.c.get(url))["sessions"][0]["tasks"][0]["result"] == "alone"
    lab.finish(aid)


def test_12_platform(lab):
    aid = lab.start("12-platform")
    dims = lab.c.get("/api/templates").json()["fit_gap_dimensions"]
    lab.artefact("fit_gap", "12-platform", structured={"columns": [], "rows": [
        {"dimension": d, "need": "n", "observed_or_documented": "o", "evidence_type": "assumption", "gap": "g", "severity": "low"} for d in dims]})
    lab.text("vendor_memo", "12-platform")
    assert lab.ok(lab.c.get(f"/api/projects/{lab.pid}/mcp/parity"))["parity"] is None
    lab.post(f"/api/projects/{lab.pid}/mcp/parity")
    lab.finish(aid)


def test_retry_keeps_the_first_attempt_and_nothing_was_approved(lab):
    first = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/exercises"))["exercises"][0]["attempt_id"]
    again = lab.start("first-session")
    assert again != first
    e = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/exercises"))["exercises"][0]
    assert [a["id"] for a in e["attempts"]] == [again, first] and e["attempts"][1]["status"] == "submitted"
    arts = [o for o in lab.c.get(f"/api/projects/{lab.pid}/graph").json()["objects"] if o["type_key"] == "artefact" and o["attributes"].get("exercise_key")]
    assert arts and all(o["attributes"]["lifecycle"] == "draft" and o["attributes"]["learning_record"] for o in arts)
    skills = lab.ok(lab.c.get(f"/api/projects/{lab.pid}/skills"))
    assert {c["adoption_state"] for c in skills["competencies"]} == {"none recorded"}, "a solo simulation is never adoption"


# ---------------------------------------------------------------- optional local models

def test_meaning_is_optional_permission_filtered_and_never_the_answer(lab, monkeypatch):
    from ontology_explorer import local_models as L
    q, who = "What is FixIt's emergency call-out rate?", "svc-support-agent"
    url = f"/api/projects/{lab.pid}/ask"
    base = lab.post(url, query=q, as_user=who, save=False)
    assert base["by_meaning"] is None
    assert lab.post(url, query=q, as_user=who, save=False, semantic=True)["by_meaning"]["status"] == "off"
    monkeypatch.setenv("EXPLORER_EMBED_MODEL", "fake")
    seen = []
    monkeypatch.setattr(L, "embed", lambda texts, timeout=60: (seen.extend(texts), [[1.0, 0.0] for _ in texts])[1])
    r = lab.post(url, query=q, as_user=who, save=False, semantic=True)
    assert r["by_meaning"]["status"] == "ok" and r["answer"] == base["answer"]
    assert not any("€145" in t for t in seen), "a restricted passage never reaches the model"
    monkeypatch.undo()
    monkeypatch.setenv("EXPLORER_EMBED_MODEL", "fake")
    monkeypatch.setenv("EXPLORER_OLLAMA_URL", "http://models.example.com:11434")
    r = lab.post(url, query=q, as_user=who, save=False, semantic=True)
    assert r["by_meaning"]["status"] == "unavailable" and r["answer"] == base["answer"], "only this computer is accepted"
