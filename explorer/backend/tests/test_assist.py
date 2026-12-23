"""Built-in Claude, with a stand-in `claude` command that returns fixed output, and owner mode."""
import json
import os
import stat

import pytest

from test_real_sources import _project, repo  # noqa: F401  (fixture)


def _fake_claude(tmp_path, monkeypatch, payload: dict):
    """A `claude` executable that records its arguments and stdin, and prints a Claude Code JSON result."""
    log = tmp_path / "claude-call.json"
    exe = tmp_path / "claude"
    exe.write_text("#!/usr/bin/env python3\nimport json, sys\n"
                   f"json.dump({{'argv': sys.argv[1:], 'stdin': sys.stdin.read()}}, open({str(log)!r}, 'w'))\n"
                   f"print(json.dumps({{'type': 'result', 'is_error': False, 'result': '', "
                   f"'structured_output': {payload!r}, 'usage': {{'input_tokens': 10, 'output_tokens': 5}}, "
                   f"'modelUsage': {{'claude-opus-5-6': {{}}}}}}))\n")
    exe.chmod(exe.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("EXPLORER_LLM", "claude-code")
    monkeypatch.setenv("EXPLORER_CLAUDE_BIN", str(exe))
    return log


def test_ask_claude_uses_only_permitted_passages_and_checks_citations(client, repo, tmp_path, monkeypatch):
    pid = _project(client, "AIASK")
    assert client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo)}).status_code == 200
    passages = client.post(f"/api/projects/{pid}/ask", json={"query": "pairing single-use code"}).json()["passages"]
    first = passages[0]
    log = _fake_claude(tmp_path, monkeypatch, {
        "status": "answered", "answer": f"A browser pairs once with a code. [{first['source']} {first['locator']}]",
        "citations": [{"source": first["source"], "locator": first["locator"]}, {"source": "SRC-999", "locator": "§9"}],
        "gaps": []})
    r = client.post(f"/api/projects/{pid}/assist/ask", json={"query": "pairing single-use code"})
    assert r.status_code == 200, r.text
    d = r.json()
    assert d["status"] == "answered" and [c["source"] for c in d["citations"]] == [first["source"]]
    assert d["dropped_citations"] == ["SRC-999 §9"] and d["llm"]["provider"] == "claude-code"
    call = json.loads(log.read_text())
    assert "--tools" in call["argv"] and call["argv"][call["argv"].index("--tools") + 1] == ""
    assert "--strict-mcp-config" in call["argv"] and "single-use code" in call["stdin"]
    assert "<material>" in call["stdin"]


def test_ask_claude_skips_the_model_when_nothing_matches(client, repo, tmp_path, monkeypatch):
    pid = _project(client, "AIASK")
    log = _fake_claude(tmp_path, monkeypatch, {"status": "answered", "answer": "x", "citations": [], "gaps": []})
    d = client.post(f"/api/projects/{pid}/assist/ask", json={"query": "zzqqxx nonexistent"}).json()
    assert d["status"] == "cannot_answer" and d["llm"] is None and not log.exists()


def test_llm_off_is_reported(client, repo, monkeypatch):
    pid = _project(client, "AIASK")
    monkeypatch.setenv("EXPLORER_LLM", "off")
    assert client.get("/api/assist/status").json()["provider"] == "off"
    r = client.post(f"/api/projects/{pid}/assist/ask", json={"query": "pairing single-use code"})
    assert r.status_code == 503 and r.json()["error"]["code"] == "llm_off"


def test_draft_requirements_are_proposals_by_the_agent(client, repo, tmp_path, monkeypatch):
    pid = _project(client, "AIDRAFT")
    assert client.post(f"/api/projects/{pid}/codebase/sync", json={"path": str(repo)}).status_code == 200
    objs = client.get(f"/api/projects/{pid}/graph").json()["objects"]
    store = [o for o in objs if o["type_key"] == "service" and o["title"] == "SampleStore"][0]
    test_name = [o for o in objs if o["type_key"] == "test"][0]["title"]
    log = _fake_claude(tmp_path, monkeypatch, {"requirements": [{
        "title": "Store notes durably", "statement": "The store keeps every saved note in SQLite.", "kind": "functional",
        "priority": "must", "rationale": "Store.swift is the only persistence.", "evidence": ["Sources/SampleStore/Store.swift:2"],
        "criteria": [{"given": "a saved note", "when": "the app restarts", "then": "the note is still there"}],
        "verified_by": [test_name, "a test that does not exist"]}], "open_questions": ["Is deletion permanent?"]})
    r = client.post(f"/api/projects/{pid}/objects/{store['id']}/assist/draft-requirements", json={"focus": "persistence"})
    assert r.status_code == 200, r.text
    d = r.json()
    assert len(d["proposed"]) == 1 and len(d["proposed"][0]["criteria"]) == 1 and len(d["proposed"][0]["verified_by"]) == 1
    assert any("Store.swift" in f for f in d["code_read"]) and d["open_questions"] == ["Is deletion permanent?"]
    assert "public final class Store" in json.loads(log.read_text())["stdin"]
    review = client.get(f"/api/projects/{pid}/review").json()
    prop = {p["title"]: p for p in review["proposals"]}
    assert prop["Store notes durably"]["by_handle"] == "claude-agent" and prop["Store notes durably"]["by_kind"] == "service"
    assert any(l["label"] == "implements" or l["type_key"] == "implements" for l in review["proposed_links"])
    # the owner accepts it; only then is it more than a draft
    rid = prop["Store notes durably"]["id"]
    ok = client.patch(f"/api/objects/{rid}", json={"expected_version": prop["Store notes durably"]["lock_version"], "status": "open"})
    assert ok.status_code == 200, ok.text
    assert "Store notes durably" not in {p["title"] for p in client.get(f"/api/projects/{pid}/review").json()["proposals"]}


def test_only_the_owner_can_ask_for_drafts(client, repo, auditor, tmp_path, monkeypatch):
    pid = _project(client, "AIDRAFT")
    objs = client.get(f"/api/projects/{pid}/graph").json()["objects"]
    store = [o for o in objs if o["type_key"] == "service"][0]
    _fake_claude(tmp_path, monkeypatch, {"requirements": [], "open_questions": []})
    r = auditor.post(f"/api/projects/{pid}/objects/{store['id']}/assist/draft-requirements", json={})
    assert r.status_code in (403, 404)


def test_owner_mode_acts_as_the_owner_and_allows_only_practice_personas(client, monkeypatch):
    from ontology_explorer.config import settings
    monkeypatch.setattr(settings, "owner", "ramon")
    s = client.get("/api/session", headers={"X-Explorer-Actor": "dps-ops"}).json()
    assert s["actor"]["handle"] == "dps-ops" and s["practising"] is True
    s = client.get("/api/session", headers={"X-Explorer-Actor": "claude-agent"}).json()
    assert s["actor"]["handle"] == "ramon" and s["practising"] is False and s["owner"] == "ramon"
    assert {u["handle"] for u in s["users"]} - {"ramon"} == {u["handle"] for u in s["users"] if u["simulated"]}
    assert {i["key"] for i in s["integrations"]} >= {"claude", "cortex", "writing"}
