"""Model library, second round: SQL fidelity, files from other tools, models from a project's own flows, compare, approval."""
import base64
import json
import urllib.parse
import zlib

import pytest

from ontology_explorer import flows
from ontology_explorer import model_formats as F
from ontology_explorer import model_imports as I

SQL = """create type mood as enum ('ok', 'not, ok');
create table app.owner (
  id uuid primary key default gen_random_uuid(),
  name text not null default 'a -- b, c',
  created_at timestamptz not null default now()
);
create table app.item (
  id bigint generated always as identity primary key,
  owner_id uuid not null references app.owner(id) on delete cascade,
  price numeric(10,2) check (price > 0 and price is not null),
  unique (owner_id, price),
  constraint sane check (price < 1000)
);
create index item_owner on app.item (owner_id);
comment on table app.item is 'things; sold';
"""


def test_sql_keeps_defaults_checks_actions_and_other_statements():
    a = F.PARSERS["sql_ddl"](SQL)
    out = F.GENERATORS["sql_ddl"](a)
    for want in ("default gen_random_uuid()", "'a -- b, c'", "generated always as identity", "on delete cascade", "check (price > 0 and price is not null)",
                 "unique (owner_id, price)", "constraint sane check (price < 1000)", "create index item_owner", "'things; sold'", "('ok', 'not, ok')"):
        assert want in out, f"{want!r} lost in:\n{out}"
    assert F.differences(a, F.PARSERS["sql_ddl"](out)) == []
    assert F.GENERATORS["sql_ddl"](F.PARSERS["sql_ddl"](out)) == out
    assert "references app.owner (id)" in out and out.index("create type") < out.index("create table app.owner") < out.index("create table app.item")
    price = next(c for n in a["nodes"] if n["id"] == "item" for c in n["attrs"]["columns"] if c["name"] == "price")
    assert price["nullable"], "'is not null' inside a check does not make the column required"


def test_generated_sql_runs_in_postgres(fresh_database):
    """Cyclic references, named keys and a partitioned table: load the original and the regenerated DDL, compare the catalogue."""
    import os

    import psycopg
    sql = """create table a (id bigint, b_id bigint, constraint a_pk primary key (id));
create table b (id bigint primary key, a_id bigint);
create table log (id bigint, at date not null default current_date) partition by range (at);
alter table only a add constraint a_b foreign key (b_id) references b(id) on delete set null;
alter table b add constraint b_a foreign key (a_id) references a(id);
"""
    q = """select c.relname, a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull, pg_get_expr(d.adbin, d.adrelid)
           from pg_class c join pg_namespace n on n.oid=c.relnamespace join pg_attribute a on a.attrelid=c.oid and a.attnum>0
           left join pg_attrdef d on d.adrelid=c.oid and d.adnum=a.attnum where n.nspname = any(%s) and c.relkind in ('r','p') order by 1,2"""
    k = """select conrelid::regclass::text, contype::text, pg_get_constraintdef(o.oid) from pg_constraint o
           join pg_namespace n on n.oid=o.connamespace where n.nspname = any(%s) order by 1,2,3"""
    seen = []
    for text in (SQL + sql, F.GENERATORS["sql_ddl"](F.PARSERS["sql_ddl"](SQL + sql))):
        with psycopg.connect(os.environ["EXPLORER_CATALOG_DSN"].replace("explorer_catalog_ro", "explorer_admin")) as c:
            c.execute("create schema app")
            c.execute("create schema trial")
            c.execute("set local search_path = trial, app")
            c.execute(text)
            seen.append((c.execute(q, [["app", "trial"]]).fetchall(), c.execute(k, [["app", "trial"]]).fetchall()))
            c.rollback()
    assert seen[0] == seen[1] and len(seen[0][0]) > 10


DRAWIO = """<mxfile><diagram name="P"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
<mxCell id="a" value="&lt;b&gt;Receive&lt;/b&gt; request" style="rounded=1" vertex="1" parent="1"><mxGeometry x="10" y="20" width="120" height="60" as="geometry"/></mxCell>
<mxCell id="b" value="Urgent?" style="rhombus" vertex="1" parent="1"><mxGeometry x="10" y="120" width="120" height="60" as="geometry"/></mxCell>
<mxCell id="e" value="next" style="edgeStyle=x" edge="1" parent="1" source="a" target="b"/>
<mxCell id="loose" edge="1" parent="1" source="a"/></root></mxGraphModel></diagram></mxfile>"""
PUML = """@startuml
!theme plain
package "Core" {
  [API] as api
  database "Store" as db
}
actor User
User --> api : asks
api ..> db : reads
class Order {
  * id : uuid
  --
  total : numeric
}
Order "1" *-- "many" Line
@enduml"""
BPMN = """<definitions xmlns="http://www.omg.org/spec/BPMN/20100524/MODEL"><process id="p"><laneSet><lane id="l1" name="Desk"><flowNodeRef>t</flowNodeRef></lane></laneSet>
<startEvent id="s"/><userTask id="t" name="Check"/><exclusiveGateway id="g" name="OK?"/><endEvent id="e"/>
<sequenceFlow id="f1" sourceRef="s" targetRef="t"/><sequenceFlow id="f2" sourceRef="t" targetRef="g"/><sequenceFlow id="f3" sourceRef="g" targetRef="e" name="yes"/></process></definitions>"""
TTL = """@prefix skos: <http://www.w3.org/2004/02/skos/core#> . @prefix owl: <http://www.w3.org/2002/07/owl#> .
@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . @prefix x: <http://x.test/> .
x:repair a skos:Concept ; skos:prefLabel "Repair"@en, "Reparatie"@nl .
x:urgent a skos:Concept ; skos:prefLabel "Emergency repair"@en ; skos:altLabel "spoedreparatie"@nl ; skos:broader x:repair .
x:Building a owl:Class . x:Office a owl:Class ; rdfs:subClassOf x:Building ."""
JSCHEMA = json.dumps({"$schema": "https://json-schema.org/draft/2020-12/schema", "title": "Order", "type": "object", "required": ["id"],
                      "properties": {"id": {"type": "string"}, "lines": {"type": "array", "items": {"$ref": "#/$defs/Line"}}},
                      "$defs": {"Line": {"type": "object", "properties": {"sku": {"type": "string"}}}}})
OAS = "openapi: 3.0.0\ninfo: {title: T, version: '1'}\npaths:\n  /orders:\n    get:\n      operationId: listOrders\n      responses:\n        '200': {description: ok}\n"
SAMPLES = [("a.drawio", DRAWIO, "drawio", 2, 1), ("a.puml", PUML, "plantuml", 5, 3), ("a.bpmn", BPMN, "bpmn_xml", 4, 3), ("a.ttl", TTL, "rdf_turtle", 4, 2),
           ("a.json", JSCHEMA, "json_schema", 2, 1), ("a.yaml", OAS, "openapi_yaml", None, None)]


@pytest.mark.parametrize("name,text,fmt,nodes,edges", SAMPLES)
def test_reads_files_from_other_tools(name, text, fmt, nodes, edges):
    assert I.detect(name, text) == fmt == I.detect("", text)
    st = F.PARSERS[fmt](text)
    if nodes is not None:
        assert (len(st["nodes"]), len(st["edges"])) == (nodes, edges), st
    assert st["nodes"]


def test_reader_details():
    d = F.PARSERS["drawio"](DRAWIO)
    assert {n["label"]: n["kind"] for n in d["nodes"]} == {"Receive request": "process", "Urgent?": "decision"}
    assert d["attrs"]["skipped"] == 1
    inner = DRAWIO[DRAWIO.index("<mxGraphModel>"):DRAWIO.index("</diagram>")]
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    packed = base64.b64encode(c.compress(urllib.parse.quote(inner).encode()) + c.flush()).decode()
    assert F.PARSERS["drawio"](f'<mxfile><diagram name="P">{packed}</diagram></mxfile>')["nodes"] == d["nodes"]
    p = {n["id"]: n for n in F.PARSERS["plantuml"](PUML)["nodes"]}
    assert p["db"]["kind"] == "data" and [c["name"] for c in p["Order"]["attrs"]["columns"]] == ["id", "total"]
    b = {n["id"]: n for n in F.PARSERS["bpmn_xml"](BPMN)["nodes"]}
    assert b["g"]["kind"] == "decision" and b["t"]["group"] == "l1"
    t = {n["label"]: n for n in F.PARSERS["rdf_turtle"](TTL)["nodes"]}
    assert t["Emergency repair"]["attrs"]["alt_nl"] == ["spoedreparatie"]


@pytest.mark.parametrize("fmt,text", [
    ("drawio", '<!DOCTYPE x [<!ENTITY a "b">]><mxfile/>'), ("bpmn_xml", '<!DOCTYPE x SYSTEM "file:///etc/passwd"><definitions/>'),
    ("drawio", "<mxfile><diagram>not base64!</diagram></mxfile>"), ("plantuml", "@startuml\n!include http://x.test/a\n@enduml"),
    ("plantuml", "@startuml\nstart\n:Do it;\nstop\n@enduml"), ("rdf_turtle", "@prefix a: <"), ("openapi_yaml", "openapi: [")])
def test_hostile_or_unsupported_input_is_a_clear_error(fmt, text):
    with pytest.raises(F.FormatError):
        F.PARSERS[fmt](text)


def test_owl_export_is_valid_turtle():
    st = F.PARSERS["rdf_turtle"](TTL)
    again = F.PARSERS["rdf_turtle"](I.to_owl(st))
    assert {n["label"] for n in st["nodes"]} == {n["label"] for n in again["nodes"]}


def test_flow_definition_and_handover():
    d = flows.parse_definition("Starts with: a call. Steps: log it; check who; assign. Ends with: a visit. Proof kept: the log.")
    assert d["steps"] == ["log it", "check who", "assign"] and d["starts with"] == "a call" and d["ends with"] == "a visit"
    assert flows.parse_definition("Just a term.") == {}
    assert flows.is_handover("Intake hands over to planning") and not flows.is_handover("Same people")


def make(client, pid, t, title, attrs=None):
    r = client.post(f"/api/projects/{pid}/objects", json={"type_key": t, "title": title, "attributes": attrs or {}})
    assert r.status_code == 200, r.text
    return r.json()["object"]


def link(client, t, a, b, why=""):
    r = client.post("/api/links", json={"type_key": t, "source_id": a["id"], "target_id": b["id"], "rationale": why})
    assert r.status_code == 200, r.text


@pytest.fixture(scope="module")
def flowproj(client, cmp):
    r = client.post(f"/api/workspaces/{cmp['ws']['id']}/projects", json={"name": "Flow case", "key": "FLOWCASE", "description": "x"})
    assert r.status_code == 200, r.text
    pid = r.json()["id"]
    text = "Starts with: {}. Steps: read it; is it complete?; file it. Ends with: done. Proof kept: a note."
    g = make(client, pid, "concept", "Intake", {"definition": "Everything that arrives"})
    a = make(client, pid, "concept", "Receive", {"definition": text.format("mail")})
    b = make(client, pid, "concept", "Plan", {"definition": text.format("a request")})
    link(client, "broader", a, g)
    link(client, "related", a, b, "Receive hands over to Plan")
    return pid, a, b


def test_generates_from_flows_written_as_concepts(client, flowproj):
    pid, a, b = flowproj
    ms = client.get(f"/api/projects/{pid}/models").json()
    by = {g["kind"]: g for g in ms["generators"]}
    assert by["process"]["applies"] and by["capability_map"]["applies"]
    assert not by["architecture"]["applies"] and by["architecture"]["reason"]
    assert {f["title"] for f in ms["flows"]} == {"Receive", "Plan"}
    made = client.post(f"/api/projects/{pid}/models/generate-missing").json()["created"]
    assert {"process", "capability_map"} <= {m["kind"] for m in made}
    assert client.post(f"/api/projects/{pid}/models/generate-missing").json()["created"] == []
    m = client.get(f"/api/models/{next(x['id'] for x in made if x['kind'] == 'process')}").json()
    e = m["attributes"]["structure"]["edges"]
    assert [(x["source"], x["target"], x["kind"]) for x in e] == [(a["stable_id"], b["stable_id"], "handover")]
    assert m["status_label"] == "draft"
    one = client.post(f"/api/projects/{pid}/models", json={"kind": "process", "title": "Receive", "origin": "generated", "generator": {"flow": a["stable_id"]}})
    assert one.status_code == 200, one.text
    st = client.get(f"/api/models/{one.json()['id']}").json()["attributes"]["structure"]
    assert [n["label"] for n in st["nodes"] if n["kind"] == "decision"] == ["is it complete?"]


def test_editable_copy_compare_and_approval(client, flowproj):
    pid = flowproj[0]
    gen = next(m for m in client.get(f"/api/projects/{pid}/models").json()["models"] if m["kind"] == "process")
    c = client.post(f"/api/models/{gen['id']}/editable-copy")
    assert c.status_code == 200, c.text
    c = c.json()
    assert c["attributes"]["origin"] == "authored" and any(d["other_stable_id"] == gen["stable_id"] for d in c["dependencies"])
    st = c["attributes"]["structure"]
    st["nodes"].append({"id": "extra", "kind": "process", "label": "Tell the customer", "attrs": {}})
    r = client.put(f"/api/models/{c['id']}/structure", json={"structure": st, "expected_version": c["lock_version"], "reason": "Add a step"})
    assert r.status_code == 200, r.text
    d = client.get(f"/api/models/{c['id']}/diff", params={"a": 1, "b": r.json()["revision_no"]}).json()
    assert [n["label"] for n in d["structure"]["nodes_added"]] == ["Tell the customer"] and "Tell the customer" in d["source_diff"]
    ok = client.post(f"/api/models/{c['id']}/approve", json={"reason": "Checked", "expected_revision": r.json()["revision_no"]})
    assert ok.status_code == 200, ok.text


def test_an_agent_cannot_approve(client, flowproj):
    from fastapi.testclient import TestClient
    from ontology_explorer.app import app
    pid = flowproj[0]
    m = client.get(f"/api/projects/{pid}/models").json()["models"][0]
    ws = client.get(f"/api/models/{m['id']}").json()["workspace_id"]
    from ontology_explorer.db import engine, execute
    with engine().begin() as conn:
        execute(conn, "insert into membership(workspace_id, user_id, role) select cast(:w as uuid), id, 'owner' from app_user where handle='claude-agent' on conflict do nothing", w=ws)
    with TestClient(app) as agent:
        agent.headers["X-Explorer-Actor"] = "claude-agent"
        r = agent.post(f"/api/models/{m['id']}/approve", json={"reason": "x", "expected_revision": 1})
    assert r.status_code == 403 and r.json()["error"]["code"] == "approver_only", r.text


def test_catalogue_category_and_coverage(client, flowproj):
    cov = client.get("/api/library/coverage").json()
    p = next(x for x in cov["projects"] if x["id"] == flowproj[0])
    assert p["categories"]["strategic"] == 1 and p["categories"]["architectural"] == 0
