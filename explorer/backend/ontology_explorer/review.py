"""Daily review: a short queue built from real changes, never from decorative metrics."""
from __future__ import annotations

from sqlalchemy.engine import Connection

from .core import dependency_cycles, get_state, hidden_ids, load_project
from .db import rows
from .evidence import coverage


def daily_review(conn: Connection, actor: dict, project_id, since=None) -> dict:
    p = load_project(conn, actor, project_id)
    state = get_state(conn, actor, project_id)
    since = since or state.get("last_seen_at")
    hid = [str(x) for x in hidden_ids(conn, actor, p["workspace_id"])]
    changed = rows(conn, """
        select e.id, e.action, e.target_kind, e.target_id, e.summary, e.reason, e.created_at, u.handle as actor
        from audit_event e left join app_user u on u.id=e.actor_id
        where e.project_id=:p and e.action not in ('position') and (cast(:since as timestamptz) is null or e.created_at > cast(:since as timestamptz))
          and not (e.target_id = any(cast(:hid as uuid[]))) and not exists (select 1 from design_link dl where dl.id = e.target_id and (dl.source_id = any(cast(:hid as uuid[])) or dl.target_id = any(cast(:hid as uuid[]))))
        order by e.created_at desc, e.id desc limit 40""", p=p["id"], since=since, hid=hid)
    questions = rows(conn, """
        select o.id, o.stable_id, o.title, o.type_key, o.status, q.question from design_object o
        cross join lateral jsonb_array_elements_text(coalesce(o.attributes->'open_questions', '[]'::jsonb)) as q(question)
        where o.project_id=:p and o.retired_at is null and not (o.id = any(cast(:hid as uuid[]))) order by o.stable_id""", p=p["id"], hid=hid)
    decisions = rows(conn, """select id, stable_id, title, type_key, status, attributes->>'question' as question from design_object
                              where project_id=:p and type_key='decision' and status in ('open','draft','proposed') and retired_at is null
                              order by stable_id""", p=p["id"])
    proposed_links = rows(conn, """
        select l.id, l.type_key, l.rationale, lt.label, s.id as source_id, s.stable_id as source, d.id as target_id, d.stable_id as target
        from design_link l join link_type lt on lt.key=l.type_key join design_object s on s.id=l.source_id join design_object d on d.id=l.target_id
        where l.project_id=:p and l.confidence='inferred' and l.retired_at is null
          and not (s.id = any(cast(:hid as uuid[]))) and not (d.id = any(cast(:hid as uuid[]))) order by s.stable_id""", p=p["id"], hid=hid)
    proposals = rows(conn, """
        select o.id, o.stable_id, o.title, o.type_key, o.lock_version, o.attributes->>'statement' as statement,
               u.handle as by_handle, u.kind as by_kind, o.updated_at
        from design_object o left join app_user u on u.id=o.updated_by
        where o.project_id=:p and o.status='proposed' and o.type_key <> 'decision' and o.retired_at is null
          and not (o.id = any(cast(:hid as uuid[]))) order by o.type_key desc, o.stable_id""", p=p["id"], hid=hid)
    pending = rows(conn, """
        select f.id, f.stable_id, f.title, b.version_no as latest_version, b.approved_at,
               (select count(*) from audit_event e where e.project_id=f.project_id and e.created_at > b.approved_at
                  and e.action in ('update','link','unlink','create','retire')) as changes_since
        from design_object f left join lateral (select * from baseline b where b.feature_id=f.id order by version_no desc limit 1) b on true
        where f.project_id=:p and f.type_key='feature' and f.retired_at is null order by f.stable_id""", p=p["id"])
    awaiting = [x for x in pending if x["latest_version"] is None or x["changes_since"]]
    cov = coverage(conn, actor, project_id)
    stale = [{"requirement": r["stable_id"], "requirement_id": r["id"], "criterion": c["stable_id"], "criterion_id": c["id"],
              "coverage": c["coverage"]}
             for r in cov["requirements"] for c in r["criteria"] if c["coverage"] in ("stale", "failing")]
    missing = [{"requirement": r["stable_id"], "requirement_id": r["id"], "title": r["title"]}
               for r in cov["requirements"] if not r["criteria"]]
    return {"project": {"id": str(p["id"]), "name": p["name"]}, "since": since, "changed": changed,
            "open_questions": questions, "open_decisions": decisions, "proposed_links": proposed_links,
            "proposals": proposals,
            "awaiting_approval": awaiting, "stale_evidence": stale, "missing_criteria": missing,
            "cycles": dependency_cycles(conn, p["id"])}
