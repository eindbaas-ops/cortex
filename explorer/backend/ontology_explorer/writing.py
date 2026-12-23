"""Writing: every piece from idea and sources, through Composer, to review and publication on Convergency.

Joined, not merged. CORTEX keeps its own database, Composer keeps writing, and the editorial desk keeps the only
route to the public site. The Explorer reads CORTEX's database read-only (SQLite opened with mode=ro, no writes,
no locks held) and links out: "Open in Composer" opens the piece in the local Composer, and a published piece
links to its public page. Nothing here can approve, publish or change a piece.

The database is found at $CORTEX_DB, else at ~/Library/Application Support/Cortex/cortex.sqlite (the CORTEX
default). The CORTEX app records what Convergency confirmed (publication receipts), so the stages below come from
CORTEX's own records.
"""
from __future__ import annotations

import json
import os
import re
import sqlite3
from datetime import datetime, timezone
from pathlib import Path

from .core import ApiError

WRITING_KINDS = ("manuscript", "newsletterEdition")
SOURCE_KINDS = {"source", "annotation", "quotation", "weblink"}
IDEA_KINDS = {"idea", "note", "question", "researchHypothesis", "convergencePoint", "concept", "theory", "claim",
              "finding", "framework", "dossier", "investmentThesis"}
STAGES = ["Idea", "Drafting", "In review", "Approved", "Awaiting confirmation", "Live", "Revised"]


def enabled() -> bool:
    """Off unless asked for: the owner keeps their writing out of the Explorer (EXPLORER_WRITING=on shows it)."""
    return os.environ.get("EXPLORER_WRITING", "off").lower() in ("1", "on", "true")


def db_path() -> Path | None:
    p = os.environ.get("CORTEX_DB") or str(Path.home() / "Library" / "Application Support" / "Cortex" / "cortex.sqlite")
    p = Path(p).expanduser()
    return p if p.is_file() else None


def _ts(v) -> str | None:
    if v in (None, ""):
        return None
    try:
        return datetime.fromtimestamp(float(v), tz=timezone.utc).isoformat(timespec="seconds")
    except (TypeError, ValueError):
        return str(v)


def _connect(path: Path) -> sqlite3.Connection:
    c = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=2)
    c.row_factory = sqlite3.Row
    c.execute("pragma query_only = on")
    return c


def _cols(c, table) -> set[str]:
    return {r[1] for r in c.execute(f'pragma table_info("{table}")')}


def _setting(c, key) -> str | None:
    try:
        r = c.execute("select value from settings where key=?", (key,)).fetchone()
        return r[0] if r else None
    except sqlite3.Error:
        return None


def stage(status: str, pub: dict | None) -> str:
    if pub and pub.get("awaiting_confirmation"):
        return "Awaiting confirmation"
    if status == "Published" or (pub and pub.get("live")):
        return "Live"
    return {"Draft": "Drafting", "Review": "In review", "Approved": "Approved", "Revised": "Revised"}.get(status, "Drafting")


def pieces(conn=None, actor=None, limit: int = 300) -> dict:
    path = db_path()
    if not path:
        return {"connected": False, "database": None, "pieces": [], "stages": STAGES,
                "note": "No CORTEX database found. Set CORTEX_DB to its path (the CORTEX default is "
                        "~/Library/Application Support/Cortex/cortex.sqlite)."}
    try:
        c = _connect(path)
    except sqlite3.Error as e:
        raise ApiError(502, "cortex_unreadable", f"Could not open the CORTEX database read-only: {e}")
    try:
        port = _setting(c, "composer.port") or "4310"
        port = port if re.fullmatch(r"\d{2,5}", port.strip()) else "4310"
        conv = {}
        try:
            conv = json.loads(_setting(c, "convergency.config") or "{}")
        except ValueError:
            pass
        has_pub = "publications" in {r[0] for r in c.execute("select name from sqlite_master where type='table'")}
        has_rcpt = "publication_receipts" in {r[0] for r in c.execute("select name from sqlite_master where type='table'")}
        pub_cols = _cols(c, "publications") if has_pub else set()
        qs = ",".join("?" * len(WRITING_KINDS))
        out = []
        for r in c.execute(f"""select id, kind, title, status, body, fields, created_at, updated_at from records
                               where kind in ({qs}) order by updated_at desc limit ?""", (*WRITING_KINDS, limit)):
            rid = r["id"]
            linked = c.execute("""select l.relation, case when l.from_id=? then 'out' else 'in' end as dir,
                                         x.id, x.kind, x.title, x.status
                                  from links l join records x on x.id = case when l.from_id=? then l.to_id else l.from_id end
                                  where l.from_id=? or l.to_id=?""", (rid, rid, rid, rid)).fetchall()
            sources = [{"id": x["id"], "kind": x["kind"], "title": x["title"], "relation": x["relation"], "direction": x["dir"]}
                       for x in linked if x["kind"] in SOURCE_KINDS]
            ideas = [{"id": x["id"], "kind": x["kind"], "title": x["title"], "relation": x["relation"], "direction": x["dir"]}
                     for x in linked if x["kind"] in IDEA_KINDS]
            pub = None
            if has_pub:
                p = c.execute("select * from publications where record_id=?", (rid,)).fetchone()
                if p:
                    pub = {"approved_at": _ts(p["approved_at"]), "revision": p["revision_number"],
                           "published_at": _ts(p["published_at"]), "public_url": p["public_url"],
                           "awaiting_confirmation": bool("pending_key" in pub_cols and p["pending_key"])}
                if has_rcpt:
                    rc = c.execute("""select status, url, persisted, revision, confirmed_at from publication_receipts
                                      where record_id=? order by revision desc, confirmed_at desc limit 1""", (rid,)).fetchone()
                    if rc:
                        pub = (pub or {}) | {"receipt": {"status": rc["status"], "url": rc["url"], "persisted": bool(rc["persisted"]),
                                                         "revision": rc["revision"], "confirmed_at": _ts(rc["confirmed_at"])},
                                             "live": bool(rc["persisted"]) and rc["status"] in ("published", "duplicate")}
            words = len(re.findall(r"\w+", r["body"] or ""))
            st = stage(r["status"], pub)
            out.append({"id": rid, "kind": r["kind"], "title": r["title"], "status": r["status"] or "Draft", "stage": st,
                        "words": words, "created_at": _ts(r["created_at"]), "updated_at": _ts(r["updated_at"]),
                        "ideas": ideas, "sources": sources, "publication": pub,
                        "composer_url": f"http://127.0.0.1:{port}/composer/#open={rid}",
                        "public_url": (pub or {}).get("public_url") or ((pub or {}).get("receipt") or {}).get("url") or None})
        counts = {s: sum(1 for p in out if p["stage"] == s) for s in STAGES}
        return {"connected": True, "database": str(path), "composer": f"http://127.0.0.1:{port}/composer/",
                "convergency": {"public": conv.get("publicBaseURL") or None, "status": conv.get("statusBaseURL") or None,
                                "desk": os.environ.get("EXPLORER_DESK_URL") or None},
                "pieces": out, "stages": STAGES, "counts": counts,
                "note": "Read-only view of CORTEX. Writing happens in Composer; approval and publication stay in CORTEX "
                        "and on the editorial desk."}
    finally:
        c.close()
