"""Small operator commands that have no screen yet.

  python -m ontology_explorer.admin grant <workspace-slug> <handle> <viewer|editor|owner>
  python -m ontology_explorer.admin revoke <workspace-slug> <handle>
"""
from __future__ import annotations

import sys

from .db import execute, row, tx


def grant(slug: str, handle: str, role: str) -> str:
    if role not in ("viewer", "editor", "owner"):
        raise SystemExit("role is viewer, editor or owner")
    with tx() as c:
        if handle == "claude-agent":
            from .lab.mcp import ensure_agent
            ensure_agent(c, handle)
        w = row(c, "select id, name from workspace where slug=:s", s=slug)
        u = row(c, "select id, kind from app_user where handle=:h", h=handle)
        if not w or not u:
            raise SystemExit(f"No workspace '{slug}' or no identity '{handle}'.")
        if u["kind"] == "service" and role == "owner":
            raise SystemExit("An agent identity cannot own a workspace.")
        execute(c, """insert into membership(workspace_id, user_id, role) values (:w,:u,:r)
                      on conflict (workspace_id, user_id) do update set role=excluded.role""", w=w["id"], u=u["id"], r=role)
        return f"{handle} is now {role} in {w['name']}."


def revoke(slug: str, handle: str) -> str:
    with tx() as c:
        execute(c, """delete from membership where workspace_id=(select id from workspace where slug=:s)
                      and user_id=(select id from app_user where handle=:h)""", s=slug, h=handle)
        return f"{handle} removed from {slug}."


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["grant"] and len(a) == 4:
        print(grant(a[1], a[2], a[3]))
    elif a[:1] == ["revoke"] and len(a) == 3:
        print(revoke(a[1], a[2]))
    else:
        raise SystemExit(__doc__)
