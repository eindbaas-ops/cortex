"""Who a request acts as.

Without owner mode (EXPLORER_OWNER unset) the X-Explorer-Actor header picks any local identity: a labelled simulation.
In owner mode the request acts as the owner. The header may only pick a fictional practice persona (simulated), and
those personas are members of example workspaces only, so they never see real work.
"""
from __future__ import annotations

from .config import settings
from .db import row, tx


def resolve(header: str | None) -> str:
    h = (header or "").strip().lower()
    if not settings.owner:
        return h or settings.default_actor
    if not h or h == settings.owner:
        return settings.owner
    with tx() as c:
        u = row(c, "select simulated from app_user where handle=:h", h=h)
    return h if u and u["simulated"] else settings.owner
