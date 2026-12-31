"""Type registry: the object types and link types the first workflow needs.

Extension mechanism (see docs/EXTENSIONS.md): add an ObjectType or LinkType here, give it a JSON Schema
for its attributes and the permitted source/target types, then restart. `sync_registry` upserts the
registry into the object_type / link_type tables at startup, so no migration is needed for a new type.
Removing a type that is in use is refused by the foreign keys.
"""
from __future__ import annotations

from dataclasses import dataclass, field

STR = {"type": "string", "maxLength": 20000}
STR_LIST = {"type": "array", "items": {"type": "string", "maxLength": 4000}, "maxItems": 200}
COMMON = {
    "description": STR,
    "reason": STR,
    "open_questions": STR_LIST,
    "illustrative": {"type": "boolean"},
    "simulated": {"type": "boolean"},
    "tags": STR_LIST,
    # where an observed object comes from in a real repository: {repository, path, line, commit}
    "code_ref": {"type": "object", "additionalProperties": {"type": ["string", "integer", "null"]}},
    # the latest real test run that touched this object: {commit, outcome, ran_at, runner}
    "last_run": {"type": "object", "additionalProperties": {"type": ["string", "integer", "null"]}},
    "evidence": {"type": "array", "items": {"type": "string", "maxLength": 300}, "maxItems": 20},
    "metrics": {"type": "object", "additionalProperties": {"type": ["integer", "number"]}},
}


def schema(props: dict | None = None, required: list[str] | None = None) -> dict:
    return {
        "type": "object",
        "additionalProperties": False,
        "properties": {**COMMON, **(props or {})},
        "required": required or [],
    }


@dataclass(frozen=True)
class ObjectType:
    key: str
    family: str
    label: str
    id_prefix: str
    attr_schema: dict = field(default_factory=schema)
    # fields shown as primary editable properties in the inspector, in order
    fields: tuple[str, ...] = ()


@dataclass(frozen=True)
class LinkType:
    key: str
    label: str
    inverse_label: str
    description: str
    source_types: tuple[str, ...]
    target_types: tuple[str, ...]
    acyclic: bool = False
    # at most this many live links of this type may leave one source object (None = unbounded)
    max_out: int | None = None


DATE = {"type": "string", "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"}
LIFECYCLE = {"enum": ["draft", "reviewed", "approved", "superseded", "archived"]}
BIG = {"type": "string", "maxLength": 500000}

OBJECT_TYPES: list[ObjectType] = [
    # business
    ObjectType("objective", "business", "Objective", "OBJ", schema({"measure": STR}), ("description", "measure")),
    ObjectType("stakeholder", "business", "Stakeholder", "STK", schema({"role": STR, "interest": STR}), ("role", "interest")),
    ObjectType("process", "business", "Process", "PRC", schema({"steps": STR_LIST}), ("description", "steps")),
    # engineering
    ObjectType("feature", "engineering", "Feature", "FEAT", schema({
        "problem": STR, "actor": STR, "outcome": STR, "current_process": STR,
        "scope": STR_LIST, "exclusions": STR_LIST, "constraints": STR_LIST,
        "target_repository": STR, "base_revision": STR, "base_revision_verified": {"type": "boolean"},
        "requesting_department": STR, "frequency": STR, "savings": STR,
        "inputs": STR_LIST, "outputs": STR_LIST, "systems": STR_LIST, "security": STR,
    }), ("problem", "actor", "outcome", "current_process", "scope", "exclusions", "constraints",
         "target_repository", "base_revision")),
    ObjectType("story", "engineering", "User story", "STORY", schema({
        "as_a": STR, "i_want": STR, "so_that": STR,
        "main_path": STR_LIST, "alternatives": STR_LIST, "failures": STR_LIST,
    }), ("as_a", "i_want", "so_that", "main_path", "alternatives", "failures")),
    ObjectType("requirement", "engineering", "Requirement", "REQ", schema({
        "statement": STR,
        "kind": {"enum": ["functional", "quality", "constraint", "business_rule"]},
        "priority": {"enum": ["must", "should", "could"]},
    }), ("statement", "kind", "priority", "reason")),
    ObjectType("criterion", "engineering", "Acceptance criterion", "AC", schema({
        "given": STR, "when": STR, "then": STR,
    }), ("given", "when", "then")),
    ObjectType("decision", "engineering", "Decision", "DEC", schema({
        "question": STR, "options": STR_LIST, "chosen": STR, "consequences": STR,
    }), ("question", "options", "chosen", "consequences")),
    ObjectType("service", "engineering", "Service / component", "SVC", schema({
        "responsibility": STR, "owning_system": STR, "interface": STR,
    }), ("responsibility", "owning_system", "interface")),
    ObjectType("test", "engineering", "Test", "TEST", schema({
        "kind": {"enum": ["unit", "integration", "end_to_end", "manual"]},
        "location": STR, "expected": STR,
    }), ("kind", "location", "expected")),
    # data
    ObjectType("db_table", "data", "Table", "TBL", schema({
        "logical_id": STR, "schema_name": STR, "table_name": STR, "source": STR,
    }), ("logical_id", "description")),
    ObjectType("db_column", "data", "Column", "COL", schema({
        "logical_id": STR, "data_type": STR, "nullable": {"type": "boolean"}, "source": STR,
    }), ("logical_id", "data_type", "nullable", "description")),
    # research
    ObjectType("question", "research", "Research question", "RQ", schema({
        "framing": STR, "assumptions": STR_LIST, "competing_explanations": STR_LIST,
        "evidence_gaps": STR_LIST, "outline": STR_LIST, "citations": STR_LIST, "passage": STR,
    }), ("framing", "passage", "assumptions", "competing_explanations", "evidence_gaps", "outline", "citations")),
    # automation
    ObjectType("skill", "automation", "Skill", "SKL", schema({
        "version": STR, "input_contract": STR, "output_contract": STR,
    }), ("version", "input_contract", "output_contract")),
    ObjectType("model", "automation", "Model", "MDL", schema({
        "provider": STR, "selection": STR, "fallback": STR,
    }), ("provider", "selection", "fallback")),
    # knowledge (context engineering)
    ObjectType("concept", "knowledge", "Concept", "CON", schema({
        "facet": {"enum": ["building_type", "process", "document_type", "sensitivity", "role", "general"]},
        "pref_label_en": STR, "pref_label_nl": STR, "alt_en": STR_LIST, "alt_nl": STR_LIST,
        "definition": STR, "examples": STR_LIST, "exclusions": STR_LIST, "scope_note": STR,
        "top_concept": {"type": "boolean"}, "redirect_to": STR, "merged_from": STR_LIST,
    }), ("facet", "pref_label_en", "pref_label_nl", "alt_en", "alt_nl", "definition", "examples", "exclusions", "scope_note")),
    ObjectType("source", "knowledge", "Source", "SRC", schema({
        "source_system": {"enum": ["slack", "gong", "drive", "notion", "pdf", "ticketing", "manual", "webhook", "folder", "web", "law"]},
        "origin_system": STR, "external_id": STR, "external_revision": STR, "doc_type": STR, "owner": STR, "steward": STR,
        "language": {"enum": ["en", "nl", "mixed"]}, "audience": STR_LIST,
        "sensitivity": {"enum": ["public", "internal", "restricted"]},
        "effective_from": DATE, "effective_to": DATE, "review_date": DATE,
        "authority": {"enum": ["authoritative", "superseded", "informal", "duplicate", "reference", "unknown"]},
        "lifecycle": LIFECYCLE, "verification": {"enum": ["unverified", "verified", "disputed"]},
        "locator": STR, "content_sha256": STR, "ingestion_run": STR, "fixture": {"type": "boolean"},
    }), ("doc_type", "owner", "steward", "language", "audience", "sensitivity", "effective_from", "effective_to",
         "review_date", "authority", "lifecycle", "verification", "locator")),
    ObjectType("claim", "knowledge", "Claim", "CLM", schema({
        "claim_key": STR, "value": STR, "unit": STR, "kind": {"enum": ["claim", "interpretation"]},
        "passage_ordinal": {"type": "integer"}, "source_revision": {"type": "integer"},
        "verification": {"enum": ["unverified", "verified", "disputed"]}, "applies_to": STR,
    }), ("claim_key", "value", "unit", "kind", "verification", "applies_to")),
    # formal logic for ideas: statements in a checkable notation, and arguments the solver has checked
    ObjectType("proposition", "knowledge", "Proposition", "PROP", schema({
        "natural": STR, "formal": STR, "symbols": STR,
        "role": {"enum": ["premise", "conclusion", "definition", "assumption", "consequence", "counterexample"]},
    }), ("natural", "formal", "symbols", "role")),
    ObjectType("argument", "knowledge", "Argument", "ARG", schema({
        "natural": STR, "premises": STR_LIST, "conclusion": STR, "symbols": STR,
        "verdict": {"enum": ["valid", "invalid", "undecided", "premises_inconsistent", "unchecked"]},
        "explanation": STR, "countermodel": {"type": "object"}, "checked_at": STR, "checker": STR,
    }), ("natural", "premises", "conclusion", "symbols", "verdict", "explanation")),
    ObjectType("artefact", "knowledge", "Artefact", "ART", schema({
        "template": {"enum": ["discovery", "nav_tree", "policy", "procedure", "decision_record", "faq", "incident_lesson",
                              "style_guide", "announcement", "data_dictionary", "metadata_template", "access_matrix",
                              "vendor_escalation", "onboarding_kit", "fit_gap", "vendor_memo", "briefing", "escalation_route",
                              "ownership", "other"]},
        "body": {"type": "string", "maxLength": 100000}, "structured": {"type": ["object", "array"]},
        "lifecycle": LIFECYCLE, "effective_from": DATE, "review_date": DATE, "learning_record": {"type": "boolean"},
        "exercise_key": STR,
    }), ("template", "body", "lifecycle", "effective_from", "review_date")),
    ObjectType("case_item", "knowledge", "Case to classify", "CASE", schema({"text": STR, "lang": STR}), ("text",)),
    # business ontology (Delta Property Services case)
    ObjectType("building", "business", "Building", "BLD", schema({"address": STR, "units": {"type": "integer"}}), ("address", "units")),
    ObjectType("supplier", "business", "Supplier", "SUP", schema({"trade": STR, "framework": {"type": "boolean"}}), ("trade", "framework")),
    ObjectType("work_order", "business", "Work order", "WO", schema({
        "ticket": STR, "amount_eur": {"type": "number"}, "priority": {"enum": ["emergency", "urgent", "planned"]},
        "reported_at": STR, "missing": STR_LIST,
    }), ("ticket", "amount_eur", "priority", "reported_at", "missing")),
    ObjectType("policy", "business", "Policy", "POL", schema({
        "rule": STR, "threshold_eur": {"type": "number"}, "effective_from": DATE, "effective_to": DATE, "lifecycle": LIFECYCLE,
    }), ("rule", "threshold_eur", "effective_from", "effective_to", "lifecycle")),
    ObjectType("role", "business", "Role", "ROLE", schema({"responsibilities": STR_LIST, "department": STR}), ("department", "responsibilities")),
    ObjectType("approval", "business", "Approval step", "APR", schema({"limit_eur": {"type": "number"}, "condition": STR}), ("limit_eur", "condition")),
    ObjectType("evidence_req", "business", "Required evidence", "EVR", schema({"kind": STR, "deadline": STR}), ("kind", "deadline")),
    # model library
    ObjectType("library_model", "modeling", "Model", "MOD", schema({
        "kind": {"enum": ["er", "pg_schema", "process", "decision_tree", "architecture", "taxonomy", "ontology",
                          "traceability", "n8n_workflow", "agent_workflow", "api_contract", "capability_map", "strategy_map", "data_schema"]},
        "format": {"enum": ["mermaid_er", "mermaid_flow", "sql_ddl", "json_graph", "n8n_json", "openapi_json", "generated",
                            "drawio", "plantuml", "bpmn_xml", "rdf_turtle", "json_schema", "openapi_yaml"]},
        "origin": {"enum": ["authored", "generated", "imported"]},
        "source_text": BIG, "source_file": STR, "source_sha256": STR,
        "generator": {"type": "object"}, "structure": {"type": "object"},
        "lifecycle": LIFECYCLE, "provenance": STR, "model_version": STR,
    }), ("kind", "format", "origin", "lifecycle", "provenance", "source_file")),
]

ENG = ("feature", "story", "requirement", "criterion", "decision", "service", "test", "skill", "model")
ANY = tuple(t.key for t in OBJECT_TYPES)

LINK_TYPES: list[LinkType] = [
    LinkType("part_of", "is part of", "contains", "Scope membership of a story, requirement or decision in a feature.",
             ("story", "requirement", "decision", "question", "process", "building"), ("feature", "building")),
    LinkType("derives_from", "derives from", "gives rise to", "A requirement or story exists because of the target.",
             ("requirement", "story", "feature", "question"), ("story", "stakeholder", "objective", "feature", "question", "requirement")),
    LinkType("requested_by", "requested by", "requested", "The stakeholder who asked for it.",
             ("feature", "story", "requirement"), ("stakeholder",)),
    LinkType("demonstrates", "demonstrates", "is demonstrated by", "An acceptance criterion that makes a requirement observable.",
             ("criterion",), ("requirement",)),
    LinkType("verifies", "verifies", "is verified by", "A test that checks a criterion or requirement.",
             ("test",), ("criterion", "requirement")),
    LinkType("implements", "implements", "is implemented by", "A service that realises a requirement or feature.",
             ("service", "skill", "model"), ("requirement", "feature")),
    LinkType("satisfies", "satisfies", "is satisfied by", "A decision that settles how a requirement is met.",
             ("decision",), ("requirement", "feature")),
    LinkType("affects", "affects", "is affected by", "The business process a feature or requirement changes.",
             ("feature", "requirement", "story"), ("process",)),
    LinkType("needs_data", "needs", "is needed by", "A requirement that depends on a data element.",
             ("requirement", "criterion"), ("db_column", "db_table")),
    LinkType("reads", "reads", "is read by", "A component reads this data.",
             ("service", "skill"), ("db_column", "db_table")),
    LinkType("writes", "writes", "is written by", "A component writes this data.",
             ("service", "skill"), ("db_column", "db_table")),
    LinkType("has_column", "has column", "belongs to", "A table's column.",
             ("db_table",), ("db_column",)),
    LinkType("flows_to", "passes to", "receives from", "Runtime hand-off along a processing path.",
             ("service", "skill", "model"), ("service", "skill", "model"), acyclic=False),
    LinkType("depends_on", "depends on", "is a dependency of", "Cannot be done or work without the target.",
             ENG + ("process",), ENG + ("process", "db_table", "db_column"), acyclic=True),
    LinkType("informs", "informs", "is informed by", "Research that shapes a design element.",
             ("question",), ENG),
    LinkType("supersedes", "supersedes", "is superseded by", "Replaces an earlier object of the same type.",
             ANY, ANY),
    # vocabulary and knowledge
    LinkType("broader", "is narrower than", "is broader than", "Concept hierarchy (a narrower kind of the target).",
             ("concept",), ("concept",), acyclic=True),
    LinkType("related", "is related to", "is related to", "Associative relation between concepts (not hierarchy).",
             ("concept",), ("concept",)),
    LinkType("classified_as", "is a", "classifies", "Classification of a real object or source by a concept.",
             tuple(k for k in ANY if k not in ("concept", "library_model")), ("concept",)),
    LinkType("extracted_from", "is extracted from", "contains claim", "A claim or interpretation and the source passage it comes from.",
             ("claim",), ("source",), max_out=1),
    LinkType("cites", "cites", "is cited by", "An artefact, policy or claim that relies on a source.",
             ("artefact", "policy", "claim", "requirement", "question"), ("source",)),
    LinkType("duplicate_of", "is a duplicate of", "has duplicate", "Same content held in another place.",
             ("source",), ("source",), max_out=1),
    LinkType("owns", "owns", "is owned by", "Accountability for an object (who decides about it).",
             ("role",), ("policy", "source", "artefact", "process", "building", "supplier", "concept")),
    LinkType("stewards", "stewards", "is stewarded by", "Day-to-day upkeep of content (not accountability).",
             ("role",), ("policy", "source", "artefact", "concept")),
    LinkType("located_in", "is located in", "has work order", "The building a work order concerns.",
             ("work_order",), ("building",), max_out=1),
    LinkType("supplied_by", "is supplied by", "supplies", "The supplier carrying out the work.",
             ("work_order",), ("supplier",), max_out=1),
    LinkType("requires_approval_from", "requires approval from", "approves", "Who must approve before work goes ahead.",
             ("work_order", "policy", "approval"), ("role",)),
    LinkType("requires_evidence", "requires", "is required by", "Evidence that must accompany the work or decision.",
             ("work_order", "policy", "approval"), ("evidence_req",)),
    LinkType("governs", "governs", "is governed by", "A policy that applies to a process, approval or work order.",
             ("policy",), ("process", "approval", "work_order")),
    # formal logic
    LinkType("premise_of", "is a premise of", "has premise", "A proposition the argument starts from.",
             ("proposition",), ("argument",)),
    LinkType("concludes", "concludes", "is concluded by", "What the argument claims follows.",
             ("argument",), ("proposition",), max_out=1),
    LinkType("formalizes", "formalizes", "is formalized by", "The idea, concept, claim or question this logic states precisely.",
             ("proposition", "argument"), ("concept", "claim", "question", "decision", "requirement", "proposition")),
    LinkType("refutes", "refutes", "is refuted by", "A counterexample or proposition that shows the target fails.",
             ("proposition", "argument"), ("proposition", "argument", "claim")),
    LinkType("entails", "entails", "follows from", "Checked: the target follows from this proposition (with the argument's other premises).",
             ("proposition",), ("proposition",)),
    # model library
    LinkType("model_depends_on", "depends on model", "is a dependency of model", "One model builds on another.",
             ("library_model",), ("library_model",), acyclic=True),
    LinkType("models", "describes", "is described by", "The design objects a model represents (and the requirements it serves).",
             ("library_model",), tuple(k for k in ANY if k != "library_model")),
]

OBJECT_TYPE_BY_KEY = {t.key: t for t in OBJECT_TYPES}
LINK_TYPE_BY_KEY = {t.key: t for t in LINK_TYPES}

# Link types followed when collecting a feature's specification scope for a baseline.
SPEC_LINKS = {"part_of", "derives_from", "requested_by", "demonstrates", "verifies", "implements", "satisfies",
              "affects", "needs_data", "reads", "writes", "has_column", "flows_to", "depends_on", "informs", "cites"}
# Link types that carry impact from data towards requirements and tests.
IMPACT_LINKS = {"needs_data", "reads", "writes", "has_column", "implements", "demonstrates", "verifies",
                "depends_on", "satisfies", "flows_to"}


def sync_registry(conn) -> None:
    from sqlalchemy import text
    import json
    for t in OBJECT_TYPES:
        conn.execute(text("""
            insert into object_type(key, family, label, id_prefix, attr_schema) values (:k,:f,:l,:p,cast(:s as jsonb))
            on conflict (key) do update set family=excluded.family, label=excluded.label,
              id_prefix=excluded.id_prefix, attr_schema=excluded.attr_schema"""),
            dict(k=t.key, f=t.family, l=t.label, p=t.id_prefix, s=json.dumps(t.attr_schema)))
    for l in LINK_TYPES:
        conn.execute(text("""
            insert into link_type(key, label, inverse_label, description, source_types, target_types, acyclic)
            values (:k,:l,:i,:d,:s,:t,:a)
            on conflict (key) do update set label=excluded.label, inverse_label=excluded.inverse_label,
              description=excluded.description, source_types=excluded.source_types,
              target_types=excluded.target_types, acyclic=excluded.acyclic"""),
            dict(k=l.key, l=l.label, i=l.inverse_label, d=l.description, s=list(l.source_types),
                 t=list(l.target_types), a=l.acyclic))


def registry_json() -> dict:
    return {
        "object_types": [
            {"key": t.key, "family": t.family, "label": t.label, "id_prefix": t.id_prefix, "fields": list(t.fields),
             "properties": {k: v for k, v in t.attr_schema["properties"].items()}}
            for t in OBJECT_TYPES],
        "link_types": [
            {"key": l.key, "label": l.label, "inverse_label": l.inverse_label, "description": l.description,
             "source_types": list(l.source_types), "target_types": list(l.target_types), "acyclic": l.acyclic,
             "max_out": l.max_out}
            for l in LINK_TYPES],
    }
