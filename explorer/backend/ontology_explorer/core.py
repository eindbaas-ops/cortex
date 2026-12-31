"""Core domain services: access control, objects, links, revisions, positions, traversal and search.

Every public function takes the acting user and checks workspace membership on the server before it
reads or writes. Callers own the transaction (db.tx()).
"""
from __future__ import annotations

import re
from collections import deque
from typing import Any

import jsonschema
from sqlalchemy.engine import Connection

from .db import execute, jsonb, row, rows, scalar
from .registry import IMPACT_LINKS, LINK_TYPE_BY_KEY, OBJECT_TYPE_BY_KEY

MAX_TRAVERSAL_DEPTH = 6
MAX_TRAVERSAL_NODES = 250


class ApiError(Exception):
    def __init__(self, status: int, code: str, message: str, detail: Any = None):
        super().__init__(message)
        self.status, self.code, self.message, self.detail = status, code, message, detail


# ---------------------------------------------------------------- actors and access

def get_actor(conn: Connection, handle: str) -> dict:
    a = row(conn, "select id, handle, display_name from app_user where handle = :h", h=handle)
    if not a:
        raise ApiError(401, "unknown_actor", f"No local user '{handle}'.")
    return a


def role_in(conn: Connection, actor: dict, workspace_id) -> str | None:
    return scalar(conn, "select role from membership where workspace_id=:w and user_id=:u",
                  w=workspace_id, u=actor["id"])


def require_workspace(conn: Connection, actor: dict, workspace_id, write: bool = False) -> str:
    role = role_in(conn, actor, workspace_id)
    if role is None:
        # Deliberately says nothing about the record: no title, no workspace name.
        raise ApiError(403, "access_denied", "You are not a member of the workspace that owns this record.")
    if write and role == "viewer":
        raise ApiError(403, "read_only", "Your role in this workspace is viewer.")
    return role


def may_approve(conn: Connection, actor: dict, workspace_id) -> bool:
    """Approval is a person's act: the workspace owner, never a service identity or a practice persona."""
    u = row(conn, "select kind, simulated from app_user where id=:i", i=actor["id"])
    return bool(u) and u["kind"] == "person" and not u["simulated"] and role_in(conn, actor, workspace_id) == "owner"


def require_approver(conn: Connection, actor: dict, workspace_id) -> None:
    if not may_approve(conn, actor, workspace_id):
        raise ApiError(403, "approver_only", "Only the owner of this workspace, a person, can approve. Agents and personas propose.")


def audit(conn: Connection, actor: dict, workspace_id, project_id, action: str, target_kind: str, target_id,
          summary: str, reason: str = "", payload: dict | None = None) -> None:
    execute(conn, """insert into audit_event(workspace_id, project_id, actor_id, action, target_kind, target_id,
                     summary, reason, payload) values (:w,:p,:a,:ac,:tk,:ti,:s,:r,cast(:pl as jsonb))""",
            w=workspace_id, p=project_id, a=actor["id"], ac=action, tk=target_kind, ti=target_id,
            s=summary[:500], r=reason, pl=jsonb(payload or {}))


def visible_sql(alias: str = "o", user_param: str = "u") -> str:
    """SQL predicate: the acting user may read this object. Restricted objects need a live grant, unless the
    actor owns the workspace (privileged diagnostics). Deny by default."""
    a, u = alias, user_param
    return (f"({a}.visibility <> 'restricted' or exists (select 1 from membership mm where mm.workspace_id={a}.workspace_id "
            f"and mm.user_id=:{u} and mm.role='owner') or exists (select 1 from object_grant gg where gg.object_id={a}.id "
            f"and gg.user_id=:{u} and gg.revoked_at is null))")


def can_read(conn: Connection, actor: dict, o: dict) -> bool:
    if o.get("visibility") != "restricted":
        return True
    if role_in(conn, actor, o["workspace_id"]) == "owner":
        return True
    return bool(scalar(conn, "select 1 from object_grant where object_id=:o and user_id=:u and revoked_at is null",
                       o=o["id"], u=actor["id"]))


def hidden_ids(conn: Connection, actor: dict, workspace_id) -> set:
    """Restricted objects in a workspace that this actor may not read."""
    return {r["id"] for r in rows(conn, f"""select o.id from design_object o where o.workspace_id=:w
                                            and o.visibility='restricted' and not {visible_sql('o')}""",
                                  w=workspace_id, u=actor["id"])}


def redact_refs(conn: Connection, actor: dict, workspace_id, objs: list[dict], key: str = "attributes") -> list[dict]:
    """Replace mentions of restricted identifiers the actor may not read inside visible objects' attributes.

    A visible artefact (a navigation tree, a note) may name a restricted record; the name alone is a disclosure.
    Applied to read responses only, never to anything written back."""
    hid = hidden_ids(conn, actor, workspace_id)
    if not hid:
        return objs
    sids = [r["stable_id"] for r in rows(conn, "select stable_id from design_object where id = any(cast(:h as uuid[]))",
                                         h=[str(h) for h in hid])]
    if not sids:
        return objs
    import re as _re
    pat = _re.compile(r"\b(" + "|".join(_re.escape(x) for x in sorted(sids, key=len, reverse=True)) + r")\b")

    def walk(v):
        if isinstance(v, str):
            return pat.sub("[restricted]", v)
        if isinstance(v, list):
            return [walk(x) for x in v]
        if isinstance(v, dict):
            return {k: walk(x) for k, x in v.items()}
        return v
    for o in objs:
        if isinstance(o.get(key), (dict, list, str)):
            o[key] = walk(o[key])
    return objs


# ---------------------------------------------------------------- workspaces and projects

def list_workspaces(conn: Connection, actor: dict) -> list[dict]:
    wss = rows(conn, """select w.id, w.slug, w.name, w.kind, w.is_example, m.role from workspace w
                        join membership m on m.workspace_id = w.id and m.user_id = :u
                        order by case w.kind when 'research' then 0 when 'venture' then 1 when 'client' then 2 else 3 end,
                                 w.name""", u=actor["id"])
    for ws in wss:
        hid = [str(x) for x in hidden_ids(conn, actor, ws["id"])]
        ws["projects"] = rows(conn, f"""
            select p.id, p.key, p.name, p.purpose, p.next_decision, p.updated_at,
                   (select count(*) from design_object o where o.project_id=p.id and o.retired_at is null and {visible_sql('o')}) as object_count,
                   (select max(e.created_at) from audit_event e where e.project_id=p.id) as last_change_at,
                   (select e.summary from audit_event e where e.project_id=p.id and e.action <> 'position'
                      and not (e.target_id = any(cast(:hid as uuid[]))) and not exists (select 1 from design_link dl where dl.id = e.target_id and (dl.source_id = any(cast(:hid as uuid[])) or dl.target_id = any(cast(:hid as uuid[]))))
                      order by e.created_at desc, e.id desc limit 1) as last_change,
                   s.last_view, s.selected_id, s.last_seen_at
            from project p left join user_project_state s on s.project_id=p.id and s.user_id=:u
            where p.workspace_id=:w and not p.archived order by p.updated_at desc""", w=ws["id"], u=actor["id"], hid=hid)
        for p in ws["projects"]:
            pts = rows(conn, """select o.id, np.x, np.y, ot.family from design_object o join object_type ot on ot.key=o.type_key
                                left join node_position np on np.object_id=o.id and np.project_id=o.project_id and np.view_key='map'
                                where o.project_id=:p and o.retired_at is null and not (o.id = any(cast(:hid as uuid[])))
                                order by o.stable_id""", p=p["id"], hid=hid)
            idx = {r["id"]: i for i, r in enumerate(pts)}
            for i, r in enumerate(pts):
                if r["x"] is None:
                    r["x"], r["y"] = (i % 6) * 260.0, (i // 6) * 140.0
            lks = rows(conn, "select source_id, target_id from design_link where project_id=:p and retired_at is null", p=p["id"])
            p["mini"] = {"nodes": [[round(r["x"]), round(r["y"]), r["family"]] for r in pts],
                         "links": [[idx[l["source_id"]], idx[l["target_id"]]] for l in lks if l["source_id"] in idx and l["target_id"] in idx]}
            p["open_decisions"] = scalar(conn, """select count(*) from design_object where project_id=:p and type_key='decision'
                                                  and status in ('open','draft','proposed') and retired_at is null""", p=p["id"])
    return wss


def load_project(conn: Connection, actor: dict, project_id, write: bool = False) -> dict:
    p = row(conn, """select p.*, w.name as workspace_name, w.slug as workspace_slug, w.kind as workspace_kind,
                     w.is_example as workspace_is_example from project p join workspace w on w.id=p.workspace_id
                     where p.id = cast(:id as uuid)""", id=str(project_id))
    if not p:
        raise ApiError(404, "not_found", "Project not found.")
    p["role"] = require_workspace(conn, actor, p["workspace_id"], write)
    return p


def create_project(conn: Connection, actor: dict, workspace_id, key: str, name: str, purpose: str = "",
                   next_decision: str = "") -> dict:
    require_workspace(conn, actor, workspace_id, write=True)
    key = key.strip().upper()
    if not re.fullmatch(r"[A-Z][A-Z0-9]{1,11}", key):
        raise ApiError(422, "invalid_key", "Project key: 2 to 12 capitals or digits, starting with a letter.")
    if scalar(conn, "select 1 from project where workspace_id=:w and key=:k", w=workspace_id, k=key):
        raise ApiError(409, "duplicate_key", f"A project with key {key} already exists in this workspace.")
    p = row(conn, """insert into project(workspace_id, key, name, purpose, next_decision, created_by)
                     values (:w,:k,:n,:pu,:nd,:a) returning *""",
            w=workspace_id, k=key, n=name.strip() or key, pu=purpose, nd=next_decision, a=actor["id"])
    audit(conn, actor, workspace_id, p["id"], "create", "project", p["id"], f"Created project {p['name']}")
    return p


def update_project(conn: Connection, actor: dict, project_id, changes: dict) -> dict:
    p = load_project(conn, actor, project_id, write=True)
    allowed = {k: v for k, v in changes.items() if k in ("name", "purpose", "next_decision")}
    if not allowed:
        return p
    sets = ", ".join(f"{k} = :{k}" for k in allowed)
    execute(conn, f"update project set {sets}, updated_at = now() where id = :id", id=p["id"], **allowed)
    audit(conn, actor, p["workspace_id"], p["id"], "update", "project", p["id"],
          "Updated project " + ", ".join(allowed))
    return load_project(conn, actor, project_id)


# ---------------------------------------------------------------- objects

OBJECT_COLS = """o.id, o.workspace_id, o.project_id, o.type_key, o.stable_id, o.title, o.status, o.design_state,
                 o.visibility, o.owner_label, o.attributes, o.revision_no, o.lock_version, o.is_example,
                 o.retired_at, o.created_at, o.updated_at,
                 (select handle from app_user u where u.id = o.updated_by) as updated_by"""


def validate_attributes(type_key: str, attributes: dict) -> None:
    t = OBJECT_TYPE_BY_KEY.get(type_key)
    if not t:
        raise ApiError(422, "unknown_type", f"Unknown object type '{type_key}'.")
    try:
        jsonschema.validate(attributes, t.attr_schema)
    except jsonschema.ValidationError as e:
        path = ".".join(str(p) for p in e.absolute_path) or "(attributes)"
        raise ApiError(422, "invalid_attributes", f"{t.label}: {path}: {e.message}")


def next_stable_id(conn: Connection, project_id, type_key: str) -> str:
    prefix = OBJECT_TYPE_BY_KEY[type_key].id_prefix
    execute(conn, "select pg_advisory_xact_lock(hashtext(cast(:p as text) || :x))", p=str(project_id), x=prefix)
    n = scalar(conn, r"""select coalesce(max(cast(substring(stable_id from '-([0-9]+)$') as int)), 0)
                         from design_object where project_id=:p and stable_id like :pre""",
               p=project_id, pre=prefix + "-%")
    return f"{prefix}-{n + 1:03d}"


def load_object(conn: Connection, actor: dict, object_id, write: bool = False, for_update: bool = False) -> dict:
    try:
        o = row(conn, f"select {OBJECT_COLS} from design_object o where o.id = cast(:id as uuid)"
                + (" for update" if for_update else ""), id=str(object_id))
    except Exception:
        raise ApiError(404, "not_found", "Object not found.")
    if not o:
        raise ApiError(404, "not_found", "Object not found.")
    require_workspace(conn, actor, o["workspace_id"], write)
    if not can_read(conn, actor, o):
        # Same answer as a missing object: a restricted record's existence is not confirmed.
        raise ApiError(404, "not_found", "Object not found.")
    return o


def find_by_stable_id(conn: Connection, actor: dict, project_id, stable_id: str) -> dict | None:
    load_project(conn, actor, project_id)
    return row(conn, f"select {OBJECT_COLS} from design_object o where o.project_id=:p and o.stable_id=:s and {visible_sql('o')}",
               p=project_id, s=stable_id, u=actor["id"])


def create_object(conn: Connection, actor: dict, project_id, type_key: str, title: str,
                  attributes: dict | None = None, status: str = "draft", stable_id: str | None = None,
                  design_state: str = "intended", owner_label: str = "", visibility: str = "project",
                  reason: str = "", is_example: bool = False) -> dict:
    p = load_project(conn, actor, project_id, write=True)
    attributes = attributes or {}
    validate_attributes(type_key, attributes)
    if not title or not title.strip():
        raise ApiError(422, "invalid_title", "A title is required.")
    if stable_id:
        if scalar(conn, "select 1 from design_object where project_id=:p and stable_id=:s", p=p["id"], s=stable_id):
            raise ApiError(409, "duplicate_stable_id", f"{stable_id} already exists in this project.")
    else:
        stable_id = next_stable_id(conn, p["id"], type_key)
    o = row(conn, """insert into design_object(workspace_id, project_id, type_key, stable_id, title, status,
                       design_state, visibility, owner_label, attributes, is_example, created_by, updated_by)
                     values (:w,:p,:t,:s,:ti,:st,:ds,:v,:ow,cast(:a as jsonb),:ex,:u,:u) returning id""",
            w=p["workspace_id"], p=p["id"], t=type_key, s=stable_id, ti=title.strip(), st=status, ds=design_state,
            v=visibility, ow=owner_label, a=jsonb(attributes), ex=is_example, u=actor["id"])
    execute(conn, """insert into object_revision(object_id, revision_no, title, status, attributes, actor_id, reason)
                     values (:o, 1, :t, :s, cast(:a as jsonb), :u, :r)""",
            o=o["id"], t=title.strip(), s=status, a=jsonb(attributes), u=actor["id"], r=reason or "Created")
    touch_project(conn, p["id"])
    audit(conn, actor, p["workspace_id"], p["id"], "create", "object", o["id"],
          f"Created {stable_id} {title.strip()}", reason)
    return load_object(conn, actor, o["id"])


def touch_project(conn: Connection, project_id) -> None:
    execute(conn, "update project set updated_at = now() where id = :p", p=project_id)


def update_object(conn: Connection, actor: dict, object_id, expected_version: int, changes: dict,
                  reason: str = "") -> dict:
    o = load_object(conn, actor, object_id, write=True, for_update=True)
    if o["retired_at"] is not None and not changes.get("_restore"):
        raise ApiError(409, "retired", f"{o['stable_id']} is retired. Restore it first.")
    if expected_version != o["lock_version"]:
        raise ApiError(409, "edit_conflict",
                       f"{o['stable_id']} changed since you opened it (you had version {expected_version}, "
                       f"it is now {o['lock_version']}, last edited by {o['updated_by']}).",
                       {"current": o})
    new_title = changes.get("title", o["title"]).strip()
    new_status = changes.get("status", o["status"])
    new_attrs = dict(o["attributes"])
    if "attributes" in changes:
        for k, v in changes["attributes"].items():
            if v is None or v == "" or v == []:
                new_attrs.pop(k, None)
            else:
                new_attrs[k] = v
    validate_attributes(o["type_key"], new_attrs)
    if not new_title:
        raise ApiError(422, "invalid_title", "A title is required.")
    meta = {k: changes[k] for k in ("owner_label", "visibility", "design_state") if k in changes}
    content_changed = (new_title != o["title"] or new_status != o["status"] or new_attrs != o["attributes"])
    if not content_changed and all(o[k] == v for k, v in meta.items()):
        return o
    rev = o["revision_no"] + (1 if content_changed else 0)
    sets = ", ".join(f"{k} = :{k}" for k in meta)
    execute(conn, f"""update design_object set title=:t, status=:s, attributes=cast(:a as jsonb), revision_no=:r,
                      lock_version = lock_version + 1, updated_by=:u, updated_at=now() {(', ' + sets) if sets else ''}
                      where id=:id""",
            t=new_title, s=new_status, a=jsonb(new_attrs), r=rev, u=actor["id"], id=o["id"], **meta)
    if content_changed:
        execute(conn, """insert into object_revision(object_id, revision_no, title, status, attributes, actor_id, reason)
                         values (:o,:r,:t,:s,cast(:a as jsonb),:u,:re)""",
                o=o["id"], r=rev, t=new_title, s=new_status, a=jsonb(new_attrs), u=actor["id"], re=reason or "Edited")
    changed = [k for k in ("title", "status") if changes.get(k, o[k]) != o[k]]
    changed += [f"attributes.{k}" for k in sorted(set(new_attrs) | set(o["attributes"]))
                if new_attrs.get(k) != o["attributes"].get(k)]
    changed += list(meta)
    touch_project(conn, o["project_id"])
    audit(conn, actor, o["workspace_id"], o["project_id"], "update", "object", o["id"],
          f"Edited {o['stable_id']}: {', '.join(changed)}", reason, {"fields": changed, "revision_no": rev})
    return load_object(conn, actor, o["id"])


def retire_object(conn: Connection, actor: dict, object_id, expected_version: int, reason: str = "") -> dict:
    o = load_object(conn, actor, object_id, write=True, for_update=True)
    if expected_version != o["lock_version"]:
        raise ApiError(409, "edit_conflict", f"{o['stable_id']} changed since you opened it.", {"current": o})
    execute(conn, "update design_object set retired_at=now(), lock_version=lock_version+1, updated_by=:u, updated_at=now() where id=:id",
            id=o["id"], u=actor["id"])
    for l in rows(conn, "select id from design_link where (source_id=:o or target_id=:o) and retired_at is null", o=o["id"]):
        _retire_link_row(conn, actor, l["id"], "Retired with " + o["stable_id"])
    audit(conn, actor, o["workspace_id"], o["project_id"], "retire", "object", o["id"], f"Retired {o['stable_id']}", reason)
    return load_object(conn, actor, o["id"])


def restore_object(conn: Connection, actor: dict, object_id) -> dict:
    o = load_object(conn, actor, object_id, write=True, for_update=True)
    execute(conn, "update design_object set retired_at=null, lock_version=lock_version+1, updated_at=now() where id=:id", id=o["id"])
    audit(conn, actor, o["workspace_id"], o["project_id"], "restore", "object", o["id"], f"Restored {o['stable_id']}")
    return load_object(conn, actor, o["id"])


def object_detail(conn: Connection, actor: dict, object_id) -> dict:
    o = load_object(conn, actor, object_id)
    o["links"] = rows(conn, f"""
        select l.id, l.type_key, l.confidence, l.rationale, l.evidence_note, l.lock_version, l.revision_no,
               case when l.source_id = :o then 'out' else 'in' end as direction,
               case when l.source_id = :o then lt.label else lt.inverse_label end as label,
               x.id as other_id, x.stable_id as other_stable_id, x.title as other_title, x.type_key as other_type
        from design_link l join link_type lt on lt.key = l.type_key
        join design_object x on x.id = case when l.source_id = :o then l.target_id else l.source_id end
        where (l.source_id = :o or l.target_id = :o) and l.retired_at is null and {visible_sql('x')}
        order by direction desc, lt.key, x.stable_id""", o=o["id"], u=actor["id"])
    o["revisions"] = rows(conn, """select r.revision_no, r.title, r.status, r.attributes, r.reason, r.created_at,
                                   u.handle as actor from object_revision r left join app_user u on u.id = r.actor_id
                                   where r.object_id = :o order by r.revision_no desc""", o=o["id"])
    o["source_refs"] = rows(conn, "select system, workspace, external_id, version, url, note from source_ref where object_id=:o order by system", o=o["id"])
    o["baselines"] = rows(conn, """select b.id, b.version_no, b.label, bo.revision_no, b.approved_at,
                                   f.stable_id as feature_stable_id
                                   from baseline_object bo join baseline b on b.id=bo.baseline_id
                                   join design_object f on f.id=b.feature_id
                                   where bo.object_id=:o order by b.approved_at desc""", o=o["id"])
    o["evidence"] = rows(conn, """select e.id, e.baseline_id, b.version_no as baseline_version, e.criterion_stable_id,
                                  e.criterion_revision_no, e.repository, e.commit_sha, e.outcome, e.review_status,
                                  e.simulated, e.source_label, e.imported_at, e.tests, e.limitations
                                  from evidence e join baseline b on b.id=e.baseline_id
                                  where e.criterion_id=:o order by e.imported_at desc""", o=o["id"])
    redact_refs(conn, actor, o["workspace_id"], [o])
    redact_refs(conn, actor, o["workspace_id"], o["revisions"])
    return o


# ---------------------------------------------------------------- links

LINK_COLS = """l.id, l.workspace_id, l.project_id, l.type_key, l.source_id, l.target_id, l.confidence, l.rationale,
               l.evidence_note, l.revision_no, l.lock_version, l.retired_at, l.created_at"""


def load_link(conn: Connection, actor: dict, link_id, write: bool = False, for_update: bool = False) -> dict:
    l = row(conn, f"select {LINK_COLS} from design_link l where l.id = cast(:id as uuid)" + (" for update" if for_update else ""),
            id=str(link_id))
    if not l:
        raise ApiError(404, "not_found", "Link not found.")
    require_workspace(conn, actor, l["workspace_id"], write)
    return l


def find_path(conn: Connection, start, goal, link_type: str, limit: int = MAX_TRAVERSAL_DEPTH * 4) -> list | None:
    """Directed path start -> goal over live links of one type (bounded BFS)."""
    prev = {start: None}
    q = deque([start])
    while q and len(prev) < MAX_TRAVERSAL_NODES:
        n = q.popleft()
        if n == goal:
            path = []
            while n is not None:
                path.append(n)
                n = prev[n]
            return list(reversed(path))
        for r in rows(conn, "select target_id from design_link where source_id=:s and type_key=:t and retired_at is null",
                      s=n, t=link_type):
            if r["target_id"] not in prev:
                prev[r["target_id"]] = n
                q.append(r["target_id"])
    return None


def create_link(conn: Connection, actor: dict, type_key: str, source_id, target_id, confidence: str = "confirmed",
                rationale: str = "", evidence_note: str = "", reason: str = "") -> dict:
    lt = LINK_TYPE_BY_KEY.get(type_key)
    if not lt:
        raise ApiError(422, "unknown_link_type", f"Unknown link type '{type_key}'.")
    if str(source_id) == str(target_id):
        raise ApiError(422, "self_link", "An object cannot link to itself.")
    src = load_object(conn, actor, source_id, write=True)
    try:
        dst = load_object(conn, actor, target_id)
    except ApiError as e:
        if e.code == "access_denied":
            raise ApiError(422, "cross_workspace_reference",
                           "The target belongs to a workspace you cannot reference from here.")
        raise
    if src["workspace_id"] != dst["workspace_id"]:
        raise ApiError(422, "cross_workspace_reference",
                       "Links must stay inside one workspace. Reference the other record through a source reference instead.")
    if src["retired_at"] or dst["retired_at"]:
        raise ApiError(422, "dangling_link", "Cannot link to a retired object.")
    if src["type_key"] not in lt.source_types or dst["type_key"] not in lt.target_types:
        raise ApiError(422, "link_not_permitted",
                       f"'{lt.label}' goes from {', '.join(lt.source_types)} to {', '.join(lt.target_types)}; "
                       f"got {src['type_key']} → {dst['type_key']}.")
    if type_key == "supersedes" and src["type_key"] != dst["type_key"]:
        raise ApiError(422, "link_not_permitted", "An object can only supersede an object of the same type.")
    if scalar(conn, "select 1 from design_link where type_key=:t and source_id=:s and target_id=:d and retired_at is null",
              t=type_key, s=src["id"], d=dst["id"]):
        raise ApiError(409, "duplicate_link", f"{src['stable_id']} already {lt.label} {dst['stable_id']}.")
    if confidence not in ("confirmed", "inferred"):
        raise ApiError(422, "invalid_confidence", "confidence is confirmed or inferred")
    if lt.max_out is not None:
        n_out = scalar(conn, "select count(*) from design_link where type_key=:t and source_id=:s and retired_at is null",
                       t=type_key, s=src["id"])
        if n_out >= lt.max_out:
            raise ApiError(422, "cardinality",
                           f"{src['stable_id']} can have at most {lt.max_out} '{lt.label}' link"
                           f"{'' if lt.max_out == 1 else 's'}. Remove the existing one first.")
    warnings = []
    if lt.acyclic:
        back = find_path(conn, dst["id"], src["id"], type_key)
        if back:
            ids = rows(conn, "select id, stable_id from design_object where id = any(:ids)", ids=back)
            names = {r["id"]: r["stable_id"] for r in ids}
            warnings.append({"code": "cycle", "message": "This creates a dependency cycle: "
                             + " → ".join([src["stable_id"]] + [names[i] for i in back])})
    l = row(conn, """insert into design_link(workspace_id, project_id, type_key, source_id, target_id, confidence,
                       rationale, evidence_note, created_by) values (:w,:p,:t,:s,:d,:c,:r,:e,:u) returning id""",
            w=src["workspace_id"], p=src["project_id"], t=type_key, s=src["id"], d=dst["id"], c=confidence,
            r=rationale, e=evidence_note, u=actor["id"])
    execute(conn, """insert into link_revision(link_id, revision_no, type_key, source_id, target_id, confidence, rationale,
                     actor_id, reason) values (:l,1,:t,:s,:d,:c,:r,:u,:re)""",
            l=l["id"], t=type_key, s=src["id"], d=dst["id"], c=confidence, r=rationale, u=actor["id"], re=reason or "Created")
    touch_project(conn, src["project_id"])
    audit(conn, actor, src["workspace_id"], src["project_id"], "link", "link", l["id"],
          f"{src['stable_id']} {lt.label} {dst['stable_id']}" + (" (inferred)" if confidence == "inferred" else ""), reason)
    out = load_link(conn, actor, l["id"])
    out["warnings"] = warnings
    return out


def update_link(conn: Connection, actor: dict, link_id, expected_version: int, changes: dict, reason: str = "") -> dict:
    l = load_link(conn, actor, link_id, write=True, for_update=True)
    if l["retired_at"]:
        raise ApiError(409, "retired", "This link was removed.")
    if expected_version != l["lock_version"]:
        raise ApiError(409, "edit_conflict", "This link changed since you opened it.", {"current": l})
    new = {k: changes.get(k, l[k]) for k in ("confidence", "rationale", "evidence_note")}
    if new["confidence"] not in ("confirmed", "inferred"):
        raise ApiError(422, "invalid_confidence", "confidence is confirmed or inferred")
    rev = l["revision_no"] + 1
    execute(conn, """update design_link set confidence=:c, rationale=:r, evidence_note=:e, revision_no=:rev,
                     lock_version=lock_version+1, updated_at=now() where id=:id""",
            c=new["confidence"], r=new["rationale"], e=new["evidence_note"], rev=rev, id=l["id"])
    execute(conn, """insert into link_revision(link_id, revision_no, type_key, source_id, target_id, confidence, rationale,
                     actor_id, reason) values (:l,:rev,:t,:s,:d,:c,:r,:u,:re)""",
            l=l["id"], rev=rev, t=l["type_key"], s=l["source_id"], d=l["target_id"], c=new["confidence"],
            r=new["rationale"], u=actor["id"], re=reason or "Edited")
    names = link_names(conn, l)
    verb = "Confirmed" if l["confidence"] == "inferred" and new["confidence"] == "confirmed" else "Edited"
    audit(conn, actor, l["workspace_id"], l["project_id"], "update", "link", l["id"], f"{verb} link {names}", reason)
    return load_link(conn, actor, l["id"])


def link_names(conn: Connection, l: dict) -> str:
    r = row(conn, """select s.stable_id as s, d.stable_id as d, lt.label from design_object s, design_object d, link_type lt
                     where s.id=:s and d.id=:d and lt.key=:t""", s=l["source_id"], d=l["target_id"], t=l["type_key"])
    return f"{r['s']} {r['label']} {r['d']}"


def _retire_link_row(conn: Connection, actor: dict, link_id, reason: str) -> None:
    l = row(conn, f"select {LINK_COLS} from design_link l where id=:id", id=link_id)
    rev = l["revision_no"] + 1
    execute(conn, "update design_link set retired_at=now(), revision_no=:r, lock_version=lock_version+1 where id=:id", r=rev, id=link_id)
    execute(conn, """insert into link_revision(link_id, revision_no, type_key, source_id, target_id, confidence, rationale,
                     retired, actor_id, reason) values (:l,:r,:t,:s,:d,:c,:ra,true,:u,:re)""",
            l=link_id, r=rev, t=l["type_key"], s=l["source_id"], d=l["target_id"], c=l["confidence"],
            ra=l["rationale"], u=actor["id"], re=reason)


def retire_link(conn: Connection, actor: dict, link_id, reason: str = "") -> dict:
    l = load_link(conn, actor, link_id, write=True, for_update=True)
    if l["retired_at"]:
        return l
    _retire_link_row(conn, actor, l["id"], reason or "Removed")
    audit(conn, actor, l["workspace_id"], l["project_id"], "unlink", "link", l["id"], f"Removed link {link_names(conn, l)}", reason)
    return load_link(conn, actor, l["id"])


# ---------------------------------------------------------------- graph, positions, traversal

def project_graph(conn: Connection, actor: dict, project_id, view_key: str = "map", include_retired: bool = False) -> dict:
    p = load_project(conn, actor, project_id)
    objs = rows(conn, f"""select {OBJECT_COLS}, np.x, np.y, np.pinned from design_object o
                          left join node_position np on np.object_id=o.id and np.project_id=o.project_id and np.view_key=:v
                          where o.project_id=:p {'' if include_retired else 'and o.retired_at is null'} and {visible_sql('o')}
                          order by o.stable_id""", p=p["id"], v=view_key, u=actor["id"])
    vis = {o["id"] for o in objs}
    links = [l for l in rows(conn, f"""select {LINK_COLS}, lt.label, lt.inverse_label from design_link l
                           join link_type lt on lt.key=l.type_key where l.project_id=:p and l.retired_at is null""", p=p["id"])
             if l["source_id"] in vis and l["target_id"] in vis]
    redact_refs(conn, actor, p["workspace_id"], objs)
    return {"project": p, "objects": objs, "links": links, "cycles": dependency_cycles(conn, p["id"])}


def save_positions(conn: Connection, actor: dict, project_id, view_key: str, positions: list[dict]) -> int:
    p = load_project(conn, actor, project_id, write=True)
    n = 0
    for pos in positions[:2000]:
        r = conn.execute(__import__("sqlalchemy").text("""
            insert into node_position(project_id, view_key, object_id, x, y, pinned)
            select :p, :v, o.id, :x, :y, :pin from design_object o where o.id = cast(:o as uuid) and o.project_id = :p
            on conflict (project_id, view_key, object_id) do update set x=excluded.x, y=excluded.y,
              pinned = node_position.pinned or excluded.pinned, updated_at=now()"""),
            dict(p=p["id"], v=view_key, o=str(pos["object_id"]), x=float(pos["x"]), y=float(pos["y"]),
                 pin=bool(pos.get("pinned", True))))
        n += r.rowcount
    return n


def unpin_positions(conn: Connection, actor: dict, project_id, view_key: str) -> None:
    p = load_project(conn, actor, project_id, write=True)
    execute(conn, "delete from node_position where project_id=:p and view_key=:v", p=p["id"], v=view_key)


def neighbourhood(conn: Connection, actor: dict, object_id, depth: int = 1, link_types: list[str] | None = None) -> dict:
    o = load_object(conn, actor, object_id)
    hidden = hidden_ids(conn, actor, o["workspace_id"])
    depth = max(1, min(depth, MAX_TRAVERSAL_DEPTH))
    seen = {o["id"]: 0}
    edges = {}
    frontier = [o["id"]]
    truncated = False
    for d in range(1, depth + 1):
        nxt = []
        for n in frontier:
            for l in rows(conn, f"""select {LINK_COLS} from design_link l where (l.source_id=:n or l.target_id=:n)
                                    and l.retired_at is null and l.workspace_id=:w""", n=n, w=o["workspace_id"]):
                if link_types and l["type_key"] not in link_types:
                    continue
                other = l["target_id"] if l["source_id"] == n else l["source_id"]
                if other in hidden:
                    continue
                edges[l["id"]] = l
                if other not in seen:
                    if len(seen) >= MAX_TRAVERSAL_NODES:
                        truncated = True
                        continue
                    seen[other] = d
                    nxt.append(other)
        frontier = nxt
    return {"root": o["id"], "objects": {str(k): v for k, v in seen.items()}, "links": [str(k) for k in edges],
            "truncated": truncated}


def impact(conn: Connection, actor: dict, object_id, max_depth: int = MAX_TRAVERSAL_DEPTH) -> dict:
    """What a change to this object may affect.

    Propagation follows the meaning of each link: anything that needs, reads, writes, depends on,
    demonstrates, verifies or implements the changed object is affected; a service that implements an
    affected requirement passes the effect to the requirements and tests around it. A path is confirmed
    only if every link on it is confirmed; otherwise it is a possible effect.
    """
    o = load_object(conn, actor, object_id)
    INBOUND = {"needs_data", "reads", "writes", "has_column", "depends_on", "demonstrates", "verifies", "implements",
               "satisfies", "part_of"}
    OUTBOUND = {"implements"}
    TERMINAL = {"feature", "objective", "stakeholder"}  # reported as affected, not expanded further
    hidden = hidden_ids(conn, actor, o["workspace_id"])
    results: dict = {}
    q = deque([(o["id"], 0, [], True)])
    visited = {o["id"]}
    truncated = False
    while q:
        n, d, path, confirmed = q.popleft()
        if d >= max_depth:
            continue
        links = rows(conn, f"""select {LINK_COLS}, lt.label, lt.inverse_label from design_link l join link_type lt on lt.key=l.type_key
                               where (l.source_id=:n or l.target_id=:n) and l.retired_at is null and l.workspace_id=:w""",
                     n=n, w=o["workspace_id"])
        for l in links:
            if l["target_id"] == n and l["type_key"] in INBOUND:
                other, verb = l["source_id"], l["label"]
            elif l["source_id"] == n and l["type_key"] in OUTBOUND:
                other, verb = l["target_id"], l["inverse_label"]
            else:
                continue
            if other in visited or other in hidden:
                continue
            if len(visited) >= MAX_TRAVERSAL_NODES:
                truncated = True
                break
            visited.add(other)
            step = {"link_id": str(l["id"]), "type": l["type_key"], "verb": verb, "confidence": l["confidence"]}
            p2 = path + [step | {"object_id": str(other)}]
            c2 = confirmed and l["confidence"] == "confirmed"
            results[other] = {"depth": d + 1, "path": p2, "confirmed": c2}
            if info_type(conn, other) not in TERMINAL:
                q.append((other, d + 1, p2, c2))
    ids = list(results)
    info = {r["id"]: r for r in rows(conn, "select id, stable_id, title, type_key, status from design_object where id = any(:ids)", ids=ids)} if ids else {}
    items = []
    for oid, r in results.items():
        x = info[oid]
        items.append({"object_id": str(oid), "stable_id": x["stable_id"], "title": x["title"], "type_key": x["type_key"],
                      "depth": r["depth"], "direct": r["depth"] == 1, "confirmed": r["confirmed"], "path": r["path"]})
    items.sort(key=lambda i: (i["depth"], i["type_key"], i["stable_id"]))
    unknowns = []
    if not items:
        unknowns.append("No recorded dependents. That means nothing is linked yet, not that nothing depends on it.")
    if o["type_key"] in ("db_column", "db_table") and not any(i["type_key"] in ("service", "skill") for i in items):
        unknowns.append("No component is recorded as reading or writing this element. Application code was not inspected.")
    unknowns.append("Runtime hand-offs (passes to) are not followed; check the processing path on the map.")
    if o["type_key"] in ("db_column", "db_table"):
        unknowns.append("Dependencies outside this workspace's catalogue (other applications, reports, n8n flows) are unknown.")
    return {"object": {"id": str(o["id"]), "stable_id": o["stable_id"], "title": o["title"], "type_key": o["type_key"]},
            "affected": items, "unknowns": unknowns, "truncated": truncated, "max_depth": max_depth}


def info_type(conn: Connection, object_id) -> str:
    return scalar(conn, "select type_key from design_object where id=:i", i=object_id)


def dependency_cycles(conn: Connection, project_id) -> list[list[str]]:
    edges: dict = {}
    for l in rows(conn, "select source_id, target_id from design_link where project_id=:p and type_key='depends_on' and retired_at is null", p=project_id):
        edges.setdefault(l["source_id"], []).append(l["target_id"])
    if not edges:
        return []
    names = {r["id"]: r["stable_id"] for r in rows(conn, "select id, stable_id from design_object where project_id=:p", p=project_id)}
    cycles, color, stack = [], {}, []

    def dfs(n, depth=0):
        if depth > 200:
            return
        color[n] = 1
        stack.append(n)
        for m in edges.get(n, []):
            if color.get(m) == 1:
                cyc = stack[stack.index(m):] + [m]
                cycles.append([names.get(i, str(i)) for i in cyc])
            elif color.get(m) is None:
                dfs(m, depth + 1)
        stack.pop()
        color[n] = 2

    for n in list(edges):
        if color.get(n) is None:
            dfs(n)
    return cycles[:20]


# ---------------------------------------------------------------- search and per-user state

def search(conn: Connection, actor: dict, q: str, project_id=None, limit: int = 30) -> list[dict]:
    q = (q or "").strip()
    if not q:
        return []
    params = dict(u=actor["id"], q=f"%{q}%", qs=q.upper(), lim=min(limit, 100))
    extra = ""
    if project_id:
        load_project(conn, actor, project_id)
        extra = "and o.project_id = :p"
        params["p"] = project_id
    return rows(conn, f"""
        select o.id, o.stable_id, o.title, o.type_key, o.project_id, p.name as project_name, p.key as project_key,
               w.name as workspace_name, o.attributes->>'logical_id' as logical_id
        from design_object o join project p on p.id=o.project_id join workspace w on w.id=o.workspace_id
        join membership m on m.workspace_id=o.workspace_id and m.user_id=:u
        where o.retired_at is null {extra} and {visible_sql('o')}
          and (o.title ilike :q or o.stable_id = :qs or o.stable_id ilike :q or o.attributes->>'logical_id' ilike :q
               or o.attributes::text ilike :q)
        order by (o.stable_id = :qs) desc, (o.title ilike :q) desc, o.stable_id limit :lim""", **params)


def get_state(conn: Connection, actor: dict, project_id) -> dict:
    load_project(conn, actor, project_id)
    s = row(conn, "select last_view, selected_id, viewport, last_seen_at from user_project_state where user_id=:u and project_id=:p",
            u=actor["id"], p=project_id)
    return s or {"last_view": "map", "selected_id": None, "viewport": {}, "last_seen_at": None}


def put_state(conn: Connection, actor: dict, project_id, state: dict) -> dict:
    load_project(conn, actor, project_id)
    cur = get_state(conn, actor, project_id)
    merged = {**cur, **{k: v for k, v in state.items() if k in ("last_view", "selected_id", "viewport")}}
    execute(conn, """insert into user_project_state(user_id, project_id, last_view, selected_id, viewport, last_seen_at)
                     values (:u,:p,:v,:s,cast(:vp as jsonb),:ls)
                     on conflict (user_id, project_id) do update set last_view=excluded.last_view,
                       selected_id=excluded.selected_id, viewport=excluded.viewport, updated_at=now()""",
            u=actor["id"], p=project_id, v=merged["last_view"] or "map", s=merged["selected_id"],
            vp=jsonb(merged["viewport"] or {}), ls=cur.get("last_seen_at"))
    return get_state(conn, actor, project_id)


def mark_seen(conn: Connection, actor: dict, project_id) -> None:
    load_project(conn, actor, project_id)
    execute(conn, """insert into user_project_state(user_id, project_id, last_seen_at) values (:u,:p,now())
                     on conflict (user_id, project_id) do update set last_seen_at=now()""", u=actor["id"], p=project_id)


def saved_views(conn: Connection, actor: dict, project_id) -> list[dict]:
    load_project(conn, actor, project_id)
    return rows(conn, "select id, name, view_key, config, created_at from saved_view where project_id=:p order by name", p=project_id)


def save_view(conn: Connection, actor: dict, project_id, name: str, view_key: str, config: dict) -> dict:
    p = load_project(conn, actor, project_id, write=True)
    r = row(conn, """insert into saved_view(project_id, name, view_key, config, created_by) values (:p,:n,:v,cast(:c as jsonb),:u)
                     on conflict (project_id, name) do update set view_key=excluded.view_key, config=excluded.config
                     returning id, name, view_key, config, created_at""",
            p=p["id"], n=name.strip()[:80] or "View", v=view_key, c=jsonb(config), u=actor["id"])
    return r


def delete_view(conn: Connection, actor: dict, project_id, view_id) -> None:
    p = load_project(conn, actor, project_id, write=True)
    execute(conn, "delete from saved_view where id=cast(:id as uuid) and project_id=:p", id=str(view_id), p=p["id"])


def add_source_ref(conn: Connection, actor: dict, object_id, ref: dict) -> None:
    o = load_object(conn, actor, object_id, write=True)
    execute(conn, """insert into source_ref(object_id, system, workspace, external_id, version, url, note)
                     values (:o,:s,:w,:e,:v,:u,:n) on conflict do nothing""",
            o=o["id"], s=ref["system"], w=ref.get("workspace", ""), e=ref["external_id"], v=ref.get("version", ""),
            u=ref.get("url", ""), n=ref.get("note", ""))
