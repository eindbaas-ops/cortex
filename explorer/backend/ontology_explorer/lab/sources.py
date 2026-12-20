"""Sources: metadata, passages per revision, claims, authority, grants and revocation.

A source is a design object of type 'source'. Its passages are stored per revision, so a claim that cites
revision 1 can still be traced to the exact text after the source moves to revision 2.
"""
from __future__ import annotations

import hashlib
from datetime import date

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import execute, row, rows, scalar

REQUIRED_META = ("owner", "steward", "language", "audience", "sensitivity", "effective_from", "review_date",
                 "authority", "lifecycle", "verification", "locator")


def sha(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def passage_hash(passages: list[dict]) -> str:
    return sha("\n\n".join(p["body"].strip() for p in passages))


def write_passages(conn: Connection, source_id, revision_no: int, passages: list[dict], run_id=None) -> str:
    for i, p in enumerate(passages, 1):
        execute(conn, """insert into source_passage(object_id, revision_no, ordinal, locator, heading, body, lang,
                         content_sha256, ingestion_run_id) values (:o,:r,:n,:loc,:h,:b,:l,:sh,:run)
                         on conflict (object_id, revision_no, ordinal) do nothing""",
                o=source_id, r=revision_no, n=i, loc=p.get("locator") or f"§{i}", h=p.get("heading", ""),
                b=p["body"].strip(), l=p.get("lang", "en"), sh=sha(p["body"].strip()), run=run_id)
    return passage_hash(passages)


def passages(conn: Connection, source_id, revision_no: int | None = None) -> list[dict]:
    if revision_no is None:
        revision_no = scalar(conn, "select max(revision_no) from source_passage where object_id=:o", o=source_id)
    return rows(conn, """select id, object_id, revision_no, ordinal, locator, heading, body, lang, content_sha256,
                         ingestion_run_id from source_passage where object_id=:o and revision_no=:r order by ordinal""",
                o=source_id, r=revision_no)


def text_changed(conn: Connection, source_id, old_rev: int, new_rev: int, ordinal: int | None = None) -> bool:
    """True if the text (one passage, or all passages) differs between two revisions."""
    q = "select ordinal, content_sha256 from source_passage where object_id=:o and revision_no=:r" + (" and ordinal=:n" if ordinal else "")
    a = {r["ordinal"]: r["content_sha256"] for r in rows(conn, q, o=source_id, r=old_rev, n=ordinal)}
    b = {r["ordinal"]: r["content_sha256"] for r in rows(conn, q, o=source_id, r=new_rev, n=ordinal)}
    return a != b


def passage_revision(conn: Connection, source_id) -> int | None:
    return scalar(conn, "select max(revision_no) from source_passage where object_id=:o", o=source_id)


def create_source(conn: Connection, actor: dict, project_id, title: str, attributes: dict, body_passages: list[dict],
                  stable_id: str | None = None, restricted: bool = False, reason: str = "", is_example: bool = False,
                  run_id=None) -> dict:
    attributes = dict(attributes)
    attributes["content_sha256"] = passage_hash(body_passages)
    o = core.create_object(conn, actor, project_id, "source", title, attributes, status="open", stable_id=stable_id,
                           visibility="restricted" if restricted else "project", reason=reason or "Source added",
                           is_example=is_example, owner_label=attributes.get("owner", ""))
    write_passages(conn, o["id"], o["revision_no"], body_passages, run_id)
    return o


def revise_source(conn: Connection, actor: dict, source_id, expected_version: int, changes: dict,
                  new_passages: list[dict] | None, reason: str) -> dict:
    """Edit metadata and optionally publish new text as a new revision. Old passages stay."""
    if not reason.strip():
        raise ApiError(422, "reason_required", "Say why the source changed.")
    o = core.load_object(conn, actor, source_id, write=True)
    if o["type_key"] != "source":
        raise ApiError(422, "not_a_source", "Not a source.")
    prev_rev = passage_revision(conn, o["id"]) or o["revision_no"]
    attrs = dict(changes.get("attributes") or {})
    if new_passages:
        attrs["content_sha256"] = passage_hash(new_passages)
    ch = {k: v for k, v in changes.items() if k in ("title", "status", "owner_label")}
    if attrs:
        ch["attributes"] = attrs
    u = core.update_object(conn, actor, o["id"], expected_version, ch, reason)
    if new_passages:
        if u["revision_no"] == o["revision_no"]:
            raise ApiError(422, "unchanged", "The new text is identical to the current revision.")
        write_passages(conn, u["id"], u["revision_no"], new_passages)
    elif u["revision_no"] != o["revision_no"]:
        # metadata-only revision: carry the same text forward so every revision has its passages
        for p in passages(conn, o["id"], prev_rev):
            execute(conn, """insert into source_passage(object_id, revision_no, ordinal, locator, heading, body, lang,
                             content_sha256, ingestion_run_id) values (:o,:r,:n,:loc,:h,:b,:l,:sh,:run)
                             on conflict do nothing""",
                    o=u["id"], r=u["revision_no"], n=p["ordinal"], loc=p["locator"], h=p["heading"], b=p["body"],
                    l=p["lang"], sh=p["content_sha256"], run=p["ingestion_run_id"])
    return u


def metadata_issues(o: dict, today: date | None = None) -> list[dict]:
    today = today or date.today()
    a = o["attributes"]
    out = []
    for f in REQUIRED_META:
        if a.get(f) in (None, "", []):
            out.append({"code": "missing_field", "field": f, "message": f"{o['stable_id']}: {f.replace('_', ' ')} is missing."})
    ef, et = a.get("effective_from"), a.get("effective_to")
    if ef and et and et < ef:
        out.append({"code": "date_order", "field": "effective_to", "message": f"{o['stable_id']}: effective to is before effective from."})
    if a.get("review_date") and a["review_date"] < today.isoformat() and a.get("lifecycle") == "approved":
        out.append({"code": "review_overdue", "field": "review_date", "message": f"{o['stable_id']}: review date {a['review_date']} has passed."})
    if a.get("lifecycle") == "superseded" and not et:
        out.append({"code": "superseded_without_end", "field": "effective_to",
                    "message": f"{o['stable_id']}: superseded but no effective-to date."})
    return out


def list_sources(conn: Connection, actor: dict, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    srcs = rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='source'
                          and o.retired_at is null and {core.visible_sql('o')} order by o.stable_id""", p=p["id"], u=actor["id"])
    for s in srcs:
        s["passages"] = passages(conn, s["id"])
        s["passage_revision"] = passage_revision(conn, s["id"])
        s["issues"] = metadata_issues(s)
        s["claims"] = rows(conn, f"""select {core.OBJECT_COLS} from design_object o join design_link l on l.source_id=o.id
                                     and l.type_key='extracted_from' and l.retired_at is null
                                     where l.target_id=:s and o.retired_at is null and {core.visible_sql('o')}
                                     order by o.stable_id""", s=s["id"], u=actor["id"])
        s["duplicate_of"] = scalar(conn, """select d.stable_id from design_link l join design_object d on d.id=l.target_id
                                            where l.source_id=:s and l.type_key='duplicate_of' and l.retired_at is null""", s=s["id"])
        s["superseded_by"] = scalar(conn, """select n.stable_id from design_link l join design_object n on n.id=l.source_id
                                             where l.target_id=:s and l.type_key='supersedes' and l.retired_at is null""", s=s["id"])
        s["grants"] = grants_for(conn, actor, s) if s["visibility"] == "restricted" else []
        s["same_content"] = []
    by_hash = {}
    for s in srcs:
        by_hash.setdefault(s["attributes"].get("content_sha256"), []).append(s["stable_id"])
    for s in srcs:
        s["same_content"] = [x for x in by_hash.get(s["attributes"].get("content_sha256"), []) if x != s["stable_id"]]
    return {"sources": srcs, "required_fields": list(REQUIRED_META)}


def source_detail(conn: Connection, actor: dict, source_id) -> dict:
    s = core.load_object(conn, actor, source_id)
    if s["type_key"] != "source":
        raise ApiError(422, "not_a_source", "Not a source.")
    revs = rows(conn, "select distinct revision_no from source_passage where object_id=:o order by revision_no desc", o=s["id"])
    s["texts"] = {r["revision_no"]: passages(conn, s["id"], r["revision_no"]) for r in revs}
    s["issues"] = metadata_issues(s)
    s["grants"] = grants_for(conn, actor, s) if s["visibility"] == "restricted" else []
    return s


def trace_claim(conn: Connection, actor: dict, claim_id) -> dict:
    c = core.load_object(conn, actor, claim_id)
    if c["type_key"] != "claim":
        raise ApiError(422, "not_a_claim", "Not a claim.")
    l = row(conn, "select target_id from design_link where source_id=:c and type_key='extracted_from' and retired_at is null", c=c["id"])
    if not l:
        return {"claim": c, "source": None, "passage": None, "problem": "This claim is not linked to a source."}
    try:
        s = core.load_object(conn, actor, l["target_id"])
    except ApiError:
        return {"claim": c, "source": None, "passage": None, "problem": "The source is not available to you."}
    rev = c["attributes"].get("source_revision") or passage_revision(conn, s["id"])
    p = row(conn, """select * from source_passage where object_id=:o and revision_no=:r and ordinal=:n""",
            o=s["id"], r=rev, n=c["attributes"].get("passage_ordinal") or 1)
    run = None
    if p and p["ingestion_run_id"]:
        run = row(conn, """select r.id, r.mode, r.started_at, c.kind, c.label from ingest_run r join ingest_connector c on c.id=r.connector_id
                           where r.id=:i""", i=p["ingestion_run_id"])
    current = passage_revision(conn, s["id"])
    return {"claim": c, "source": {"id": str(s["id"]), "stable_id": s["stable_id"], "title": s["title"],
                                   "revision_no": rev, "current_revision": current, "attributes": s["attributes"]},
            "passage": p, "ingestion_run": run,
            "stale": bool(current and rev and rev < current),
            "problem": None if p else "The cited passage does not exist in that revision."}


# ---------------------------------------------------------------- grants

def grants_for(conn: Connection, actor: dict, o: dict) -> list[dict]:
    if core.role_in(conn, actor, o["workspace_id"]) != "owner":
        return []  # only owners see who else can read a restricted record
    return rows(conn, """select g.id, u.handle, u.display_name, u.kind, g.purpose, g.granted_at, g.revoked_at, g.revoke_reason
                         from object_grant g join app_user u on u.id=g.user_id where g.object_id=:o
                         order by g.revoked_at nulls first, u.handle""", o=o["id"])


def grant(conn: Connection, actor: dict, object_id, handle: str, purpose: str) -> dict:
    o = core.load_object(conn, actor, object_id, write=True)
    if core.role_in(conn, actor, o["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Only a workspace owner can grant access to restricted records.")
    u = row(conn, "select id, handle from app_user where handle=:h", h=handle)
    if not u or not core.role_in(conn, {"id": u["id"]}, o["workspace_id"]):
        raise ApiError(422, "not_a_member", f"{handle} is not a member of this workspace.")
    if scalar(conn, "select 1 from object_grant where object_id=:o and user_id=:u and revoked_at is null", o=o["id"], u=u["id"]):
        raise ApiError(409, "already_granted", f"{handle} can already read {o['stable_id']}.")
    execute(conn, "insert into object_grant(object_id, user_id, purpose, granted_by) values (:o,:u,:p,:a)",
            o=o["id"], u=u["id"], p=purpose, a=actor["id"])
    core.audit(conn, actor, o["workspace_id"], o["project_id"], "grant", "object", o["id"],
               f"Granted {handle} read access to {o['stable_id']}", purpose)
    return {"granted": handle, "object": o["stable_id"]}


def revoke(conn: Connection, actor: dict, object_id, handle: str, reason: str) -> dict:
    o = core.load_object(conn, actor, object_id, write=True)
    if core.role_in(conn, actor, o["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Only a workspace owner can revoke access.")
    if not reason.strip():
        raise ApiError(422, "reason_required", "Say why access is revoked.")
    u = row(conn, "select id from app_user where handle=:h", h=handle)
    n = conn.execute(__import__("sqlalchemy").text(
        """update object_grant set revoked_at=now(), revoked_by=:a, revoke_reason=:r
           where object_id=:o and user_id=:u and revoked_at is null"""),
        dict(a=actor["id"], r=reason, o=o["id"], u=u["id"] if u else None)).rowcount
    if not n:
        raise ApiError(404, "no_grant", f"{handle} has no live grant on {o['stable_id']}.")
    # claims extracted from this source inherit the revocation
    for c in rows(conn, """select o.id from design_object o join design_link l on l.source_id=o.id and l.type_key='extracted_from'
                           where l.target_id=:s and o.visibility='restricted'""", s=o["id"]):
        execute(conn, """update object_grant set revoked_at=now(), revoked_by=:a, revoke_reason=:r
                         where object_id=:o and user_id=:u and revoked_at is null""", a=actor["id"], r=reason, o=c["id"], u=u["id"])
    core.audit(conn, actor, o["workspace_id"], o["project_id"], "revoke", "object", o["id"],
               f"Revoked {handle}'s access to {o['stable_id']}", reason)
    return {"revoked": handle, "object": o["stable_id"]}
