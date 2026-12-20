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
]

ENG = ("feature", "story", "requirement", "criterion", "decision", "service", "test", "skill", "model")
ANY = tuple(t.key for t in OBJECT_TYPES)

LINK_TYPES: list[LinkType] = [
    LinkType("part_of", "is part of", "contains", "Scope membership of a story, requirement or decision in a feature.",
             ("story", "requirement", "decision", "question", "process"), ("feature",)),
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
]

OBJECT_TYPE_BY_KEY = {t.key: t for t in OBJECT_TYPES}
LINK_TYPE_BY_KEY = {t.key: t for t in LINK_TYPES}

# Link types followed when collecting a feature's specification scope for a baseline.
SPEC_LINKS = {"part_of", "derives_from", "requested_by", "demonstrates", "verifies", "implements", "satisfies",
              "affects", "needs_data", "reads", "writes", "has_column", "flows_to", "depends_on", "informs"}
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
             "source_types": list(l.source_types), "target_types": list(l.target_types), "acyclic": l.acyclic}
            for l in LINK_TYPES],
    }
