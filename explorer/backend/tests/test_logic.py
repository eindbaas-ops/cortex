"""Formal logic: the parser, the solver verdicts, stored arguments, and the MCP tools around them."""
import pytest

from ontology_explorer import logic
from ontology_explorer.core import ApiError


def test_valid_argument_names_the_premises_it_needs():
    r = logic.check_argument(["forall a x. Revokes(a, x) -> Granted(a, x)", "~Granted(state, citizenship)", "Raining"],
                             "~Revokes(state, citizenship)")
    assert r["verdict"] == "valid" and r["uses_premises"] == [1, 2] and r["unused_premises"] == [3]


def test_invalid_argument_comes_with_a_countermodel():
    r = logic.check_argument(["A -> B", "B"], "A")  # affirming the consequent
    assert r["verdict"] == "invalid" and "A is false" in r["countermodel"]["facts"] and "B is true" in r["countermodel"]["facts"]
    r = logic.check_argument(["forall x. exists y. Loves(x, y)"], "exists y. forall x. Loves(x, y)")
    assert r["verdict"] == "invalid" and len(r["countermodel"]["things"]) >= 2


def test_contradictory_premises_are_called_out_not_called_valid():
    assert logic.check_argument(["P", "~P"], "Q")["verdict"] == "premises_inconsistent"


def test_consistency_finds_the_clash():
    r = logic.check_consistency(["∀x (Human(x) → Mortal(x))", "Human(socrates)", "¬Mortal(socrates)", "Raining"])
    assert r["verdict"] == "inconsistent" and r["clash"] == [1, 2, 3]
    assert logic.check_consistency(["Owns(ann, house)", "ann != bob"])["verdict"] == "consistent"


@pytest.mark.parametrize("bad", ["Owns(x", "owns(a, b)", "forall . P", "P(a) & P(a, b)", ""])
def test_bad_formulas_get_a_plain_message(bad):
    with pytest.raises(ApiError) as e:
        logic.check_consistency([bad])
    assert e.value.code == "formula_error" and e.value.message


def test_record_argument_through_mcp_stores_drafts_with_the_verdict(client):
    from ontology_explorer.admin import grant
    from ontology_explorer.db import tx
    from ontology_explorer.lab import mcp
    grant("ventures", "claude-agent", "editor")
    out = mcp.handle(tx, "claude-agent", {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, write=True)
    names = {t["name"] for t in out["result"]["tools"]}
    assert {"create_project", "record_argument", "check_argument", "check_consistency", "review_queue"} <= names

    def call(name, args):
        r = mcp.handle(tx, "claude-agent", {"jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                             "params": {"name": name, "arguments": args}}, write=True)
        assert not r["result"].get("isError"), r
        import json
        return json.loads(r["result"]["content"][0]["text"])

    lp = call("list_projects", {})
    assert "ventures" in {w["slug"] for w in lp["writable_workspaces"]}
    if "IDEAS" not in {p["project"] for p in lp["projects"]}:
        assert call("create_project", {"workspace": "ventures", "key": "IDEAS", "name": "Ideas"})["project"] == "IDEAS"
    con = call("propose_object", {"project": "IDEAS", "type": "concept", "title": "Revocation needs a grant",
                                  "attributes": {"definition": "You can only take back what you gave."}, "rationale": "Ramon's hunch."})
    r = call("record_argument", {"project": "IDEAS", "title": "Only grantors revoke", "natural": "If revoking requires having granted, "
             "a state that never granted citizenship cannot revoke it.",
             "premises": [{"natural": "Whoever revokes x granted x", "formal": "forall a x. Revokes(a, x) -> Granted(a, x)"},
                          {"natural": "The state did not grant citizenship", "formal": "~Granted(state, citizenship)"}],
             "conclusion": {"natural": "The state cannot revoke citizenship", "formal": "~Revokes(state, citizenship)"},
             "symbols": "Revokes(a,x): a takes x back. Granted(a,x): a gave x.", "formalizes": [con["proposed"]],
             "rationale": "Testing the hunch."})
    assert r["check"]["verdict"] == "valid" and r["status"] == "proposed" and len(r["premises"]) == 2 and r["url"].startswith("http://127.0.0.1:")
    q = call("review_queue", {"project": "IDEAS"})
    assert r["argument"] in {d["id"] for d in q["drafts"]} and any(l["relation"] == "formalizes" for l in q["inferred_links"])
    # pure checks need no write access
    ro = mcp.handle(tx, "claude-agent", {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {
        "name": "check_argument", "arguments": {"premises": ["A -> B", "B"], "conclusion": "A"}}}, write=False)
    assert '"invalid"' in ro["result"]["content"][0]["text"]
    blocked = mcp.handle(tx, "claude-agent", {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {
        "name": "create_project", "arguments": {"workspace": "ventures", "key": "NOPE", "name": "x"}}}, write=False)
    assert blocked["result"].get("isError")


def test_recheck_after_the_owner_edits_a_formula(client):
    pid = [p for w in client.get("/api/home").json()["workspaces"] for p in w["projects"] if p["key"] == "IDEAS"][0]["id"]
    objs = client.get(f"/api/projects/{pid}/graph").json()["objects"]
    arg = [o for o in objs if o["type_key"] == "argument"][0]
    prem = [o for o in objs if o["type_key"] == "proposition" and o["attributes"].get("formal") == "~Granted(state, citizenship)"][0]
    full = client.get(f"/api/objects/{prem['id']}").json()
    ok = client.patch(f"/api/objects/{prem['id']}", json={"expected_version": full["lock_version"],
                      "attributes": {**full["attributes"], "formal": "Granted(state, citizenship)"}})
    assert ok.status_code == 200, ok.text
    r = client.post(f"/api/objects/{arg['id']}/recheck").json()
    assert r["check"]["verdict"] == "invalid"
    assert client.get(f"/api/objects/{arg['id']}").json()["attributes"]["verdict"] == "invalid"
    assert client.post("/api/logic/check", json={"premises": ["P -> Q", "P"], "conclusion": "Q"}).json()["verdict"] == "valid"
