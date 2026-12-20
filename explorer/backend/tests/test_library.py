"""Model library: parsers and generators, authored and generated models, approvals and the agent API."""
import json

import pytest

from ontology_explorer import model_formats as F

SQL = """create table research_item (
  id uuid primary key,
  title text not null,
  status text not null default 'draft'
);
create table research_source (
  id uuid primary key,
  item_id uuid not null references research_item(id),
  url text
);
"""
ER = """erDiagram
  CUSTOMER ||--o{ ORDER : places
  ORDER ||--|{ LINE_ITEM : contains
  CUSTOMER {
    uuid id PK
    text name
  }
  ORDER {
    uuid id PK
    uuid customer_id FK
  }
"""
FLOW = """flowchart TD
  A([Tenant reports leak]) --> B{Emergency?}
  B -- yes --> C[Send framework supplier]
  B -->|no| D[Schedule normal repair]
  subgraph Evidence
    H[Photos and ticket]
  end
  C --> H
"""
N8N = json.dumps({"name": "demo", "nodes": [
    {"id": "1", "name": "Schedule", "type": "n8n-nodes-base.scheduleTrigger", "position": [0, 0], "parameters": {}},
    {"id": "2", "name": "POST", "type": "n8n-nodes-base.httpRequest", "position": [200, 0], "parameters": {}}],
    "connections": {"Schedule": {"main": [[{"node": "POST", "type": "main", "index": 0}]]}}})
OPENAPI = json.dumps({"openapi": "3.0.3", "info": {"title": "x", "version": "1"},
                      "paths": {"/items": {"get": {"responses": {"200": {"description": "ok", "content": {"application/json": {
                          "schema": {"$ref": "#/components/schemas/Item"}}}}}}}},
                      "components": {"schemas": {"Item": {"type": "object", "properties": {"id": {"type": "string"}}}}}})


def same(a, b):
    a, b = F.normalise(a), F.normalise(b)
    key = lambda x: x["id"]  # noqa: E731
    return sorted(a["nodes"], key=key) == sorted(b["nodes"], key=key) and \
        sorted((e["source"], e["target"], e["kind"], e["label"]) for e in a["edges"]) == \
        sorted((e["source"], e["target"], e["kind"], e["label"]) for e in b["edges"]) and a["groups"] == b["groups"]


@pytest.mark.parametrize("fmt,text", [("sql_ddl", SQL), ("mermaid_er", ER), ("mermaid_flow", FLOW)])
def test_round_trip_is_lossless_and_stable(fmt, text):
    st = F.PARSERS[fmt](text)
    out = F.GENERATORS[fmt](st)
    st2 = F.PARSERS[fmt](out)
    assert same(st, st2)
    assert F.GENERATORS[fmt](st2) == out


def test_parsers_read_the_structure():
    sql = F.parse_sql(SQL)
    assert {n["id"] for n in sql["nodes"]} == {"research_item", "research_source"}
    assert [(e["source"], e["target"]) for e in sql["edges"]] == [("research_source", "research_item")]
    flow = F.parse_mermaid_flow(FLOW)
    assert {(e["source"], e["target"], e["label"]) for e in flow["edges"]} >= {("B", "C", "yes"), ("B", "D", "no")}
    assert next(n for n in flow["nodes"] if n["id"] == "B")["kind"] == "decision"
    assert flow["groups"] == [{"id": "Evidence", "label": "Evidence"}]
    assert len(F.parse_n8n(N8N)["edges"]) == 1
    assert {n["kind"] for n in F.parse_openapi(OPENAPI)["nodes"]} >= {"endpoint", "schema"}


def test_generated_sql_quotes_reserved_names_and_infers_named_foreign_keys():
    out = F.to_sql(F.parse_mermaid_er(ER))
    assert 'create table "ORDER"' in out
    assert 'foreign key (customer_id) references "CUSTOMER" (id)' in out
    assert "no foreign-key column named for it" in out  # ORDER contains LINE_ITEM: not invented


@pytest.mark.parametrize("fmt,text", [("sql_ddl", "create table x ("), ("mermaid_er", "erDiagram\n A ||--o{ : x"),
                                      ("mermaid_flow", "flowchart TD\n A -->"), ("n8n_json", "{"),
                                      ("openapi_json", '{"openapi":"3"}'), ("json_graph", '{"nodes":[{"id":"a"},{"id":"a"}]}')])
def test_bad_input_is_a_format_error(fmt, text):
    with pytest.raises(F.FormatError):
        F.PARSERS[fmt](text)


def test_skos_escapes_quotes():
    st = {"nodes": [{"id": "c1", "kind": "concept", "label": 'say "hi"', "attrs": {}}], "edges": [], "groups": []}
    assert '\\"hi\\"' in F.to_skos(st)


def test_import_edit_approve_and_agent_export(client, cmp):
    pid = cmp["project"]["id"]
    m = client.post(f"/api/projects/{pid}/models/import", json={"text": ER, "filename": "orders.mmd"})
    assert m.status_code == 200, m.text
    m = m.json()
    d = client.get(f"/api/models/{m['id']}").json()
    assert d["original_source"] == ER and d["editable"]["source"] and d["editable"]["structure"]
    stale = d["lock_version"]
    d2 = client.put(f"/api/models/{m['id']}/source",
                    json={"expected_version": stale, "text": ER.replace("text name", "text name\n    text email UK"), "reason": "email"})
    assert d2.status_code == 200
    assert client.put(f"/api/models/{m['id']}/source", json={"expected_version": stale, "text": ER, "reason": "x"}).status_code == 409
    bad = client.put(f"/api/models/{m['id']}/source", json={"expected_version": d2.json()["lock_version"], "text": "erDiagram\n A ||--o{ : x"})
    assert bad.status_code == 422 and bad.json()["error"]["detail"]["line"] == 2
    d = client.get(f"/api/models/{m['id']}").json()
    assert d["original_source"] == ER, "revision 1 keeps the original file verbatim"
    assert client.post(f"/api/models/{m['id']}/approve", json={"expected_revision": 1, "reason": "old"}).status_code == 409
    assert client.post(f"/api/models/{m['id']}/approve", json={"expected_revision": d["revision_no"], "reason": "reviewed"}).status_code == 200
    approved = d["revision_no"]
    st = d["attributes"]["structure"]
    st["nodes"].append({"id": "AUDIT", "kind": "entity", "label": "AUDIT", "attrs": {"columns": []}})
    d3 = client.put(f"/api/models/{m['id']}/structure", json={"expected_version": d["lock_version"], "structure": st, "reason": "audit"})
    assert d3.status_code == 200 and "AUDIT" in d3.json()["attributes"]["source_text"]
    ag = client.get(f"/api/agent/models/{cmp['project']['key']}/{m['stable_id']}").json()
    assert ag["schema"] == "explorer.model/v1" and ag["revision"] == approved and ag["latest_revision"] == approved + 1
    assert not any(n["id"] == "AUDIT" for n in ag["structure"]["nodes"]), "agents get the approved revision, not the draft"
    listed = client.get("/api/agent/models").json()["models"]
    assert any(x["id"] == m["stable_id"] for x in listed)


def test_generated_models_and_perspectives(client, cmp):
    pid = cmp["project"]["id"]
    for kind in ["er", "pg_schema", "process", "architecture", "traceability"]:
        r = client.post(f"/api/projects/{pid}/models", json={"kind": kind, "title": f"Generated {kind}", "origin": "generated"})
        assert r.status_code == 200, (kind, r.text)
        m = r.json()
        d = client.get(f"/api/models/{m['id']}").json()
        assert d["attributes"]["structure"]["nodes"], kind
        for pv in d["perspectives"]:
            name = pv if isinstance(pv, str) else pv["key"]
            assert client.get(f"/api/models/{m['id']}/export", params={"perspective": name}).status_code == 200, (kind, name)
        assert client.post(f"/api/models/{m['id']}/refresh").json()["changed"] is False
    cat = client.get("/api/library").json()
    assert {"models", "kinds"} <= set(cat)


def test_auditor_cannot_write_models(auditor, cmp):
    r = auditor.post(f"/api/projects/{cmp['project']['id']}/models/import", json={"text": ER, "filename": "x.mmd"})
    assert r.status_code in (403, 404)
