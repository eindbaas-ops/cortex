"""Local evidence import and coverage.

An import names one approved baseline. Every criterion and requirement ID must be pinned in that baseline,
and the criterion must demonstrate that requirement there; otherwise the whole import is rejected before
anything is written. A fingerprint over baseline, criterion, repository, commit and tests makes repeated
imports idempotent. Coverage marks evidence stale when the requirement or criterion has changed since the
baseline the evidence was recorded against.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

import jsonschema
from sqlalchemy.engine import Connection

from .core import ApiError, audit, load_project, require_workspace
from .db import execute, jsonb, row, rows
from .spec_export import load_baseline

SCHEMA = json.loads((Path(__file__).resolve().parents[2] / "schemas" / "evidence.v1.schema.json").read_text())

REVIEW_NOTE = ("A passing test shows the criterion was exercised at that commit. It does not imply independent review, "
               "deployment or business acceptance.")


def fingerprint(baseline_id: str, criterion: str, repository: str, commit: str, tests: list[dict]) -> str:
    canon = json.dumps(sorted(({"name": t["name"], "outcome": t["outcome"]} for t in tests), key=lambda t: t["name"]),
                       sort_keys=True)
    return hashlib.sha256(f"{baseline_id}|{criterion}|{repository}|{commit.lower()}|{canon}".encode()).hexdigest()


def import_evidence(conn: Connection, actor: dict, payload: dict) -> dict:
    try:
        jsonschema.validate(payload, SCHEMA)
    except jsonschema.ValidationError as e:
        path = "/".join(str(p) for p in e.absolute_path) or "(root)"
        raise ApiError(422, "invalid_evidence", f"{path}: {e.message}")
    b = load_baseline(conn, actor, payload["baseline_id"])
    require_workspace(conn, actor, b["workspace_id"], write=True)
    pinned = {r["stable_id"]: r for r in rows(conn, """
        select o.id, o.stable_id, o.type_key, bo.revision_no from baseline_object bo join design_object o on o.id=bo.object_id
        where bo.baseline_id=:b""", b=b["id"])}
    demonstrates = {(r["c"], r["r"]) for r in rows(conn, """
        select s.stable_id as c, d.stable_id as r from baseline_link bl
        join link_revision lr on lr.link_id=bl.link_id and lr.revision_no=bl.revision_no
        join design_object s on s.id=lr.source_id join design_object d on d.id=lr.target_id
        where bl.baseline_id=:b and lr.type_key='demonstrates' and not lr.retired""", b=b["id"])}
    errors = []
    for i, res in enumerate(payload["results"]):
        c, r = res["criterion_id"], res["requirement_id"]
        if c not in pinned or pinned[c]["type_key"] != "criterion":
            errors.append(f"results[{i}]: {c} is not an acceptance criterion in baseline v{b['version_no']}.")
        elif r not in pinned or pinned[r]["type_key"] != "requirement":
            errors.append(f"results[{i}]: {r} is not a requirement in baseline v{b['version_no']}.")
        elif (c, r) not in demonstrates:
            errors.append(f"results[{i}]: in baseline v{b['version_no']}, {c} does not demonstrate {r}.")
        for t in res["tests"]:
            if t.get("test_id") and (t["test_id"] not in pinned or pinned[t["test_id"]]["type_key"] != "test"):
                errors.append(f"results[{i}]: test {t['test_id']} is not in baseline v{b['version_no']}.")
    if errors:
        raise ApiError(422, "evidence_rejected", "Evidence rejected; nothing was imported.", {"errors": errors})
    created, unchanged, ids = 0, 0, []
    for res in payload["results"]:
        c = pinned[res["criterion_id"]]
        fp = fingerprint(str(b["id"]), res["criterion_id"], payload["repository"], payload["commit"], res["tests"])
        r = row(conn, """insert into evidence(workspace_id, project_id, baseline_id, criterion_id, criterion_stable_id,
                           requirement_stable_id, criterion_revision_no, repository, commit_sha, tests, outcome, limitations,
                           review_status, simulated, source_label, fingerprint, imported_by)
                         values (:w,:p,:b,:c,:cs,:rs,:cr,:repo,:commit,cast(:t as jsonb),:o,:lim,:rev,:sim,:src,:fp,:u)
                         on conflict (fingerprint) do nothing returning id""",
                w=b["workspace_id"], p=b["project_id"], b=b["id"], c=c["id"], cs=res["criterion_id"], rs=res["requirement_id"],
                cr=c["revision_no"], repo=payload["repository"], commit=payload["commit"].lower(), t=jsonb(res["tests"]),
                o=res["outcome"], lim=res.get("limitations", ""), rev=payload["review_status"], sim=payload["simulated"],
                src=payload.get("source_label", ""), fp=fp, u=actor["id"])
        if r:
            created += 1
            ids.append(str(r["id"]))
        else:
            unchanged += 1
    if created:
        audit(conn, actor, b["workspace_id"], b["project_id"], "evidence", "baseline", b["id"],
              f"Imported {created} evidence record(s) for baseline v{b['version_no']}"
              + (" (simulated)" if payload["simulated"] else ""), "", {"commit": payload["commit"]})
    return {"created": created, "unchanged": unchanged, "evidence_ids": ids, "baseline_version": b["version_no"],
            "note": REVIEW_NOTE}


def coverage(conn: Connection, actor: dict, project_id) -> dict:
    """Requirement × criterion × evidence matrix for the latest baseline of each feature, with stale marks."""
    p = load_project(conn, actor, project_id)
    reqs = rows(conn, """select o.id, o.stable_id, o.title, o.revision_no, o.attributes->>'kind' as kind from design_object o
                         where o.project_id=:p and o.type_key='requirement' and o.retired_at is null order by o.stable_id""", p=p["id"])
    out = []
    for r in reqs:
        crits = rows(conn, """select c.id, c.stable_id, c.title, c.revision_no from design_link l join design_object c on c.id=l.source_id
                              where l.target_id=:r and l.type_key='demonstrates' and l.retired_at is null and c.retired_at is null
                              order by c.stable_id""", r=r["id"])
        for c in crits:
            c["tests"] = rows(conn, """select t.id, t.stable_id, t.title from design_link l join design_object t on t.id=l.source_id
                                       where l.target_id=:c and l.type_key='verifies' and l.retired_at is null and t.retired_at is null
                                       order by t.stable_id""", c=c["id"])
            ev = rows(conn, """select e.id, e.outcome, e.review_status, e.simulated, e.commit_sha, e.repository, e.imported_at,
                               e.criterion_revision_no, b.version_no as baseline_version, b.id as baseline_id,
                               (select bo.revision_no from baseline_object bo where bo.baseline_id=e.baseline_id and bo.object_id=:r) as req_rev
                               from evidence e join baseline b on b.id=e.baseline_id where e.criterion_id=:c
                               order by e.imported_at desc""", c=c["id"], r=r["id"])
            for e in ev:
                e["stale"] = e["criterion_revision_no"] != c["revision_no"] or (e["req_rev"] is not None and e["req_rev"] != r["revision_no"])
            c["evidence"] = ev
            current = [e for e in ev if not e["stale"]]
            if not ev:
                c["coverage"] = "no_evidence"
            elif not current:
                c["coverage"] = "stale"
            elif any(e["outcome"] != "passed" for e in current):
                c["coverage"] = "failing"
            elif all(e["simulated"] for e in current):
                c["coverage"] = "simulated_pass"
            else:
                c["coverage"] = "passed"
        data = rows(conn, """select d.id, d.stable_id, d.title, d.attributes->>'logical_id' as logical_id from design_link l
                             join design_object d on d.id=l.target_id where l.source_id=:r and l.type_key='needs_data'
                             and l.retired_at is null order by d.stable_id""", r=r["id"])
        svcs = rows(conn, """select s.id, s.stable_id, s.title from design_link l join design_object s on s.id=l.source_id
                             where l.target_id=:r and l.type_key='implements' and l.retired_at is null order by s.stable_id""", r=r["id"])
        out.append(r | {"criteria": crits, "data": data, "services": svcs})
    return {"requirements": out, "note": REVIEW_NOTE}
