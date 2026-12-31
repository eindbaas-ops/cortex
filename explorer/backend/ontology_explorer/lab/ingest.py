"""Fixture ingestion: Slack-, Gong-, Drive- and Notion-style adapters behind one contract.

Nothing here contacts a vendor. Each connector reads a labelled, synthetic fixture shaped like that vendor's
API. Faults (revoked credential, rate limit, malformed record, unmapped permission) are injected on purpose so
they can be diagnosed and recovered. Ingestion never approves content: new sources arrive as 'reviewed'.

Common contract (explorer.ingest/v1):
  source_system, external_id, external_revision, title, created_at, updated_at,
  permissions {sensitivity, groups}, provenance {connector, locator}, passages [{heading, body, lang}], deleted
"""
from __future__ import annotations

import re
from datetime import datetime, timezone

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import execute, jsonb, row, rows, scalar
from . import sources as srcmod

MAX_ATTEMPTS = 3
GROUPS = {"all-staff": "internal", "operations": "internal", "support": "internal", "tenants": "public",
          "finance-restricted": "restricted"}

FIXTURES = {
    "slack": {"label": "Slack-style #kade-tower-ops (fixture)", "pages": [[
        {"channel": "C0KADE", "ts": "1760263200.000100", "edited": None, "user": "U_OPS_LEAD",
         "text": "Ops lead: for Kade Tower you can just sign off emergency jobs up to €7,500, Finance agreed that last year. "
                 "No need for a second quote with FixIt.", "audience": "operations"},
        {"channel": "C0KADE", "ts": "1761832800.000200", "edited": None, "user": "U_FIN",
         "text": "Finance: there is no Kade Tower exception. The procedure v3 limit applies everywhere.", "audience": "operations"},
        {"channel": "C0KADE", "ts": None, "user": "U_BOT", "text": "(attachment)", "audience": "operations"},  # malformed
    ]]},
    "gong": {"label": "Gong-style call recordings (fixture)", "pages": [[
        {"callId": "call-90114", "started": "2026-11-20T09:12:00Z", "updated": "2026-11-20T09:30:00Z",
         "title": "Call: heating failure, De Linde 2A", "audience": "support",
         "transcript": [{"speaker": "Tenant", "text": "We have had no heating since last night."},
                        {"speaker": "Support agent", "text": "That's an emergency in winter. I've logged it and a supplier is on the way."}]},
    ]]},
    "drive": {"label": "Drive-style shared folders (fixture)", "pages": [[
        {"fileId": "drive-file-9902", "revisionId": "4", "name": "emergency-repair-procedure-v3 (ops copy).docx",
         "modifiedTime": "2026-10-01T10:00:00Z", "audience": "all-staff", "copy_of": "SRC-001", "content": None},
        {"fileId": "drive-file-9950", "revisionId": "1", "name": "emergency-repair-procedure-v3-DRAFT-finance.docx",
         "modifiedTime": "2026-11-15T16:00:00Z", "audience": "finance-restricted",
         "content": [("Authorisation limits", "DRAFT (Finance): A property manager may authorise an emergency repair up to "
                      "€3,000 including VAT per incident. Above €3,000 the regional director must approve before work starts.")]},
        {"fileId": "drive-file-9977", "revisionId": "2", "name": "supplier-contacts.xlsx",
         "modifiedTime": "2026-11-16T08:00:00Z", "audience": "procurement-partners",  # unmapped group
         "content": [("Contacts", "Supplier account managers and phone numbers.")]},
    ]]},
    "notion": {"label": "Notion-style knowledge base (fixture)", "pages": [[
        {"id": "notion-page-faq-repairs", "last_edited_time": "2026-11-18T12:00:00Z", "version": "13",
         "title": "Tenant FAQ: urgent repairs", "audience": "tenants",
         "blocks": [("What counts as an emergency?", "A burst pipe, a gas smell, no heating in winter, or a power failure. Call the 24/7 line."),
                    ("Do I pay the supplier?", "No. Delta Property Services pays the supplier directly for approved repairs."),
                    ("How fast will someone come?", "For emergencies a supplier aims to arrive within 4 hours.")]},
        {"id": "notion-page-old-howto", "last_edited_time": "2026-11-19T08:00:00Z", "version": "4", "archived": True,
         "title": "Old how-to: report a leak", "audience": "tenants", "blocks": []},
    ]]},
}


def ensure_connectors(conn: Connection, project_id) -> None:
    for kind, f in FIXTURES.items():
        execute(conn, """insert into ingest_connector(project_id, kind, label, fixture) values (:p,:k,:l,:f)
                         on conflict (project_id, kind, label) do nothing""", p=project_id, k=kind, l=f["label"], f=kind)
    execute(conn, """insert into ingest_connector(project_id, kind, label, fixture) values (:p,'webhook','Local webhook (n8n demo)','')
                     on conflict (project_id, kind, label) do nothing""", p=project_id)


def normalise(kind: str, r: dict) -> dict:
    """Vendor shape → common contract. Raises ValueError for a malformed record."""
    if kind == "slack":
        if not r.get("ts") or not r.get("channel"):
            raise ValueError("Slack message without channel or ts")
        return {"source_system": "slack", "external_id": f"{r['channel']}/{r['ts']}", "external_revision": r.get("edited") or "1",
                "title": f"#{r['channel'].lower()} message {r['ts']}", "updated_at": r["ts"], "audience": r.get("audience"),
                "locator": f"slack://dps/{r['channel']}/p{r['ts'].replace('.', '')}", "doc_type": "chat message",
                "passages": [{"heading": "Message", "body": r["text"], "lang": "en"}]}
    if kind == "gong":
        if not r.get("callId"):
            raise ValueError("Call without callId")
        body = [{"heading": f"Turn {i + 1}", "body": f"{t['speaker']}: {t['text']}", "lang": "en"} for i, t in enumerate(r["transcript"])]
        return {"source_system": "gong", "external_id": r["callId"], "external_revision": r["updated"], "title": r["title"],
                "updated_at": r["updated"], "audience": r.get("audience"), "locator": f"gong://dps/calls/{r['callId']}",
                "doc_type": "call transcript", "passages": body}
    if kind == "drive":
        if not r.get("fileId"):
            raise ValueError("File without fileId")
        return {"source_system": "drive", "external_id": r["fileId"], "external_revision": r["revisionId"], "title": r["name"],
                "updated_at": r["modifiedTime"], "audience": r.get("audience"), "locator": f"drive://dps/files/{r['fileId']}",
                "doc_type": "procedure", "copy_of": r.get("copy_of"),
                "passages": None if r.get("content") is None else [{"heading": h, "body": b, "lang": "en"} for h, b in r["content"]]}
    if kind == "notion":
        if not r.get("id"):
            raise ValueError("Page without id")
        return {"source_system": "notion", "external_id": r["id"], "external_revision": r["version"], "title": r["title"],
                "updated_at": r["last_edited_time"], "audience": r.get("audience"), "locator": f"notion://dps/{r['id']}",
                "doc_type": "FAQ", "deleted": bool(r.get("archived")),
                "passages": [{"heading": h, "body": b, "lang": "en"} for h, b in r["blocks"]]}
    if kind == "folder":
        # produced by folder_source.scan from files on this machine; content is untrusted text
        for f in ("external_id", "external_revision", "title"):
            if not r.get(f):
                raise ValueError(f"missing {f}")
        return r
    if kind == "webhook":
        # untrusted input: copy only known fields, as plain strings with length limits
        for f in ("source_system", "external_id", "external_revision", "title", "passages"):
            if not r.get(f):
                raise ValueError(f"missing {f}")
        if not isinstance(r["passages"], list) or not r["passages"] or len(r["passages"]) > 200:
            raise ValueError("passages must be a list of 1 to 200 items")
        ps = []
        for x in r["passages"]:
            if not isinstance(x, dict) or not isinstance(x.get("body"), str) or not x["body"].strip():
                raise ValueError("each passage needs a text body")
            ps.append({"heading": str(x.get("heading") or "")[:200], "body": x["body"][:20000],
                       "lang": x.get("lang") if x.get("lang") in ("en", "nl") else "en"})
        aud = r.get("audience")
        return {"source_system": "webhook", "origin_system": str(r["source_system"])[:40], "external_id": str(r["external_id"])[:200],
                "external_revision": str(r["external_revision"])[:60], "title": str(r["title"])[:300],
                "updated_at": str(r.get("updated_at") or "")[:40], "audience": str(aud)[:80] if aud is not None else None,
                "locator": str(r.get("locator") or "")[:500], "doc_type": str(r.get("doc_type") or "note")[:60],
                "deleted": bool(r.get("deleted")), "passages": ps}
    raise ValueError(f"unknown connector kind {kind}")


def load_connector(conn, actor, connector_id, write=False):
    c = row(conn, "select * from ingest_connector where id=cast(:i as uuid)", i=str(connector_id))
    if not c:
        raise ApiError(404, "not_found", "Connector not found.")
    p = core.load_project(conn, actor, c["project_id"], write=write)
    return c, p


def connectors(conn, actor, project_id) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    out = rows(conn, "select * from ingest_connector where project_id=:p order by kind, label", p=p["id"])
    for c in out:
        c["last_run"] = row(conn, "select id, mode, started_at, finished_at, stats from ingest_run where connector_id=:c "
                                  "order by started_at desc limit 1", c=c["id"])
        c["failed"] = rows(conn, """select id, external_id, external_revision, error_code, error, attempts, updated_at
                                    from ingest_item where connector_id=:c and status='failed' order by updated_at desc""", c=c["id"])
        c["counts"] = {r["status"]: r["n"] for r in rows(conn, "select status, count(*) as n from ingest_item where connector_id=:c group by status", c=c["id"])}
    return out


def set_faults(conn, actor, connector_id, faults: dict, credential_state: str | None = None) -> dict:
    c, p = load_connector(conn, actor, connector_id, write=True)
    allowed = {"rate_limit_hits": int, "malformed": bool, "unmapped_permission": bool}
    if credential_state not in (None, "valid", "revoked"):
        raise ApiError(422, "invalid_credential_state", "The credential is valid or revoked.")
    clean = {k: allowed[k](v) for k, v in (faults or {}).items() if k in allowed}
    execute(conn, "update ingest_connector set faults=cast(:f as jsonb), credential_state=coalesce(:cs, credential_state) where id=:i",
            f=jsonb(clean), cs=credential_state, i=c["id"])
    core.audit(conn, actor, p["workspace_id"], p["id"], "update", "connector", c["id"],
               f"Connector {c['label']}: faults {clean or 'none'}; credential {credential_state or c['credential_state']}")
    return row(conn, "select * from ingest_connector where id=:i", i=c["id"])


def _records(c: dict) -> list[dict]:
    f = FIXTURES.get(c["fixture"] or "", {"pages": [[]]})
    recs = [r for page in f["pages"] for r in page]
    faults = c["faults"] or {}
    if not faults.get("malformed", True):
        recs = [r for r in recs if not (r.get("ts") is None and "channel" in r)]
    if not faults.get("unmapped_permission", True):
        recs = [r for r in recs if r.get("audience") in GROUPS or r.get("audience") is None]
    return recs


def _near_version(conn, project_id, passages: list[dict], rid) -> str | None:
    from .text import tokens
    if not passages:
        return None
    olds = rows(conn, f"""select o.id, o.stable_id from design_object o where o.project_id=:p and o.type_key='source'
                          and o.retired_at is null and coalesce(o.attributes->>'ingestion_run','') <> :r
                          order by o.stable_id""", p=project_id, r=str(rid))
    for o in olds:
        for ps in srcmod.passages(conn, o["id"]):
            for new in passages:
                if (new.get("heading") or "").strip().lower() != (ps["heading"] or "").strip().lower() or not ps["heading"]:
                    continue
                a, b = set(tokens(new["body"])), set(tokens(ps["body"]))
                if a and b and new["body"] != ps["body"] and len(a & b) / len(a | b) >= 0.5:
                    return o["stable_id"]
    return None


def run(conn: Connection, actor: dict, connector_id, mode: str = "sync", records: list[dict] | None = None) -> dict:
    if mode not in ("preview", "sync", "replay"):
        raise ApiError(422, "invalid_mode", "mode is preview, sync or replay")
    c, p = load_connector(conn, actor, connector_id, write=(mode != "preview"))
    log, stats = [], {"seen": 0, "imported": 0, "revised": 0, "unchanged": 0, "duplicate": 0, "conflict": 0, "deleted": 0,
                      "failed": 0, "retried": 0}
    run_row = row(conn, "insert into ingest_run(connector_id, mode, actor_id) values (:c,:m,:a) returning id",
                  c=c["id"], m=mode, a=actor["id"])
    rid = run_row["id"]

    def finish():
        execute(conn, "update ingest_run set finished_at=now(), stats=cast(:s as jsonb), log=cast(:l as jsonb) where id=:i",
                s=jsonb(stats), l=jsonb(log), i=rid)
        return {"run_id": str(rid), "mode": mode, "stats": stats, "log": log, "simulated": c["simulated"]}

    if c["credential_state"] == "revoked":
        log.append({"level": "error", "code": "invalid_auth", "message": "401 invalid_auth: the connector's token was revoked. "
                    "Nothing was fetched. Re-authorise the connector (simulated) or escalate to the vendor."})
        stats["failed"] = 0
        return finish()
    if records is None and c["kind"] == "folder":
        from .. import folder_source
        recs, skipped = folder_source.scan(c["config"] or {})
        for sk in skipped[:50]:
            log.append({"level": "info", "code": "skipped", "external_id": sk["file"], "message": f"Skipped {sk['file']}: {sk['reason']}"})
        present = {r["external_id"] for r in recs}
        for gone in rows(conn, """select distinct i.external_id from ingest_item i join design_object o on o.id=i.object_id
                                  where i.connector_id=:c and i.status in ('imported','duplicate','conflict')
                                  and coalesce(o.attributes->>'lifecycle','') <> 'archived'""", c=c["id"]):
            if gone["external_id"] not in present:
                recs.append({"source_system": "folder", "external_id": gone["external_id"], "external_revision": "deleted",
                             "title": gone["external_id"], "deleted": True})
    else:
        recs = records if records is not None else _records(c)
    faults = dict(c["faults"] or {})
    rate_hits = int(faults.get("rate_limit_hits", 0))
    cursor = "" if mode == "replay" else c["cursor"]
    newest = cursor
    for r in recs:
        stats["seen"] += 1
        try:
            item = normalise(c["kind"], r)
        except (ValueError, KeyError) as e:
            stats["failed"] += 1
            ext = r.get("ts") or r.get("fileId") or r.get("id") or r.get("callId") or "unknown"
            log.append({"level": "error", "code": "malformed", "external_id": str(ext), "message": f"Malformed record: {e}"})
            if mode != "preview":
                _fail(conn, c, str(ext), "?", "malformed", str(e), rid, r)
            continue
        # bounded retry on rate limits
        attempts = 0
        while rate_hits > 0 and attempts < MAX_ATTEMPTS:
            attempts += 1
            rate_hits -= 1
            stats["retried"] += 1
            log.append({"level": "warn", "code": "rate_limited", "external_id": item["external_id"],
                        "message": f"429 rate_limited; retry {attempts}/{MAX_ATTEMPTS} after {2 ** attempts}s (simulated backoff)"})
        if rate_hits > 0 and attempts >= MAX_ATTEMPTS:
            stats["failed"] += 1
            log.append({"level": "error", "code": "rate_limited", "external_id": item["external_id"],
                        "message": "Still rate limited after 3 attempts; queued as failed."})
            if mode != "preview":
                _fail(conn, c, item["external_id"], item["external_revision"], "rate_limited", "429 after 3 attempts", rid, r, attempts)
            continue
        if cursor and str(item.get("updated_at") or "") <= cursor and mode == "sync" and c["kind"] != "folder":
            stats["unchanged"] += 1
            continue
        aud = item.get("audience")
        if aud is not None and aud not in GROUPS:
            stats["failed"] += 1
            log.append({"level": "error", "code": "permission_unmapped", "external_id": item["external_id"],
                        "message": f"Audience '{aud}' has no mapping. Not imported: missing permissions are denied by default."})
            if mode != "preview":
                _fail(conn, c, item["external_id"], item["external_revision"], "permission_unmapped",
                      f"No permission mapping for '{aud}'", rid, r)
            continue
        outcome = _apply(conn, actor, c, p, item, rid, preview=(mode == "preview"))
        stats[outcome["status"]] = stats.get(outcome["status"], 0) + 1
        log.append({"level": "info", **outcome})
        newest = max(newest, str(item.get("updated_at") or ""))
    if mode == "sync" and newest != c["cursor"] and c["kind"] != "folder":
        execute(conn, "update ingest_connector set cursor=:c where id=:i", c=newest, i=c["id"])
    if mode != "preview":
        core.audit(conn, actor, p["workspace_id"], p["id"], "ingest", "connector", c["id"],
                   f"{mode.title()} {c['label']}: " + ", ".join(f"{k} {v}" for k, v in stats.items() if v))
    return finish()


def _fail(conn, c, ext, rev, code, msg, rid, payload, attempts=1):
    execute(conn, """insert into ingest_item(connector_id, external_id, external_revision, status, error_code, error, attempts, payload, last_run_id)
                     values (:c,:e,:r,'failed',:code,:m,:a,cast(:p as jsonb),:run)
                     on conflict (connector_id, external_id, external_revision) do update set error_code=excluded.error_code,
                       error=excluded.error, attempts=ingest_item.attempts + excluded.attempts, payload=excluded.payload,
                       last_run_id=excluded.last_run_id, updated_at=now()
                     where ingest_item.status = 'failed'  -- a revision already ingested stays ingested""",
            c=c["id"], e=ext, r=rev, code=code, m=msg, a=attempts, p=jsonb(payload), run=rid)


def _apply(conn, actor, c, p, item, rid, preview=False) -> dict:
    ext, rev = item["external_id"], item["external_revision"]
    base = {"external_id": ext, "external_revision": rev, "title": item["title"]}
    done = row(conn, """select * from ingest_item where connector_id=:c and external_id=:e and external_revision=:r
                        and status <> 'failed'""", c=c["id"], e=ext, r=rev)
    if done:
        return {**base, "status": "unchanged", "message": "Already ingested this revision (idempotent replay)."}
    existing = row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='source'
                             and o.attributes->>'external_id'=:e and o.attributes->>'source_system'=:s and o.retired_at is null""",
                   p=p["id"], e=ext, s=item["source_system"])
    passages = item.get("passages")
    if item.get("copy_of"):
        orig = row(conn, f"select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.stable_id=:s", p=p["id"], s=item["copy_of"])
        passages = [{"heading": x["heading"], "body": x["body"], "lang": x["lang"]} for x in srcmod.passages(conn, orig["id"])] if orig else []
    h = srcmod.passage_hash(passages) if passages else ""
    if item.get("deleted"):
        if preview:
            return {**base, "status": "deleted", "message": "Would archive (deleted upstream)."}
        if existing:
            srcmod.revise_source(conn, actor, existing["id"], existing["lock_version"],
                                 {"attributes": {"lifecycle": "archived"}}, None, f"Deleted upstream ({c['label']})")
        _item(conn, c, ext, rev, h, existing["id"] if existing else None, "deleted", rid, item)
        return {**base, "status": "deleted", "message": "Deleted upstream: archived, history kept." if existing else "Deleted upstream; never imported."}
    same = row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='source'
                         and o.attributes->>'content_sha256'=:h and o.retired_at is null order by o.stable_id limit 1""", p=p["id"], h=h)
    sens = item.get("sensitivity") or GROUPS.get(item.get("audience") or "", "internal")
    if existing:
        if existing["attributes"].get("content_sha256") == h:
            if not preview:
                _item(conn, c, ext, rev, h, existing["id"], "imported", rid, item)
            return {**base, "status": "unchanged", "message": f"Same content as {existing['stable_id']}; recorded the revision."}
        if preview:
            return {**base, "status": "revised", "message": f"Would add a new revision to {existing['stable_id']}."}
        u = srcmod.revise_source(conn, actor, existing["id"], existing["lock_version"],
                                 {"attributes": {"external_revision": rev, "ingestion_run": str(rid)}}, passages,
                                 f"Synced revision {rev} from {c['label']}")
        _item(conn, c, ext, rev, h, u["id"], "imported", rid, item)
        return {**base, "status": "revised", "message": f"New revision {u['revision_no']} of {u['stable_id']}; claims on the old text need re-checking."}
    # a passage with the same heading and mostly the same words as a passage in an existing source, but different text,
    # is treated as another version of that source. Only sources that existed before this run count, so preview and
    # sync reach the same verdict.
    # Version-conflict detection compares passages pairwise; on a real folder that is quadratic, so it only runs on
    # the fixture connectors. Identical content is still caught by hash.
    conflict_with = None if same or c["kind"] == "folder" else _near_version(conn, p["id"], passages or [], rid)
    status = "duplicate" if same else ("conflict" if conflict_with else "imported")
    if preview:
        msg = {"duplicate": f"Identical content to {same['stable_id'] if same else ''}: would import and mark as duplicate.",
               "conflict": f"Looks like another version of {conflict_with} with different text: would import as draft for review.",
               "imported": "Would import as a new source (lifecycle: reviewed)."}[status]
        return {**base, "status": status, "message": msg}
    attrs = {"source_system": item["source_system"], "origin_system": item.get("origin_system"), "external_id": ext, "external_revision": rev, "doc_type": item.get("doc_type", ""),
             "language": item.get("language") or "en", "audience": [item.get("audience") or ("owner" if c["kind"] == "folder" else "unknown")],
             "sensitivity": sens, "authority": "duplicate" if same else "unknown",
             "lifecycle": "draft" if conflict_with else (item.get("lifecycle") or "reviewed"),
             "verification": "unverified", "locator": item.get("locator", ""), "ingestion_run": str(rid), "fixture": bool(c["simulated"]),
             "effective_from": (item.get("updated_at") or "")[:10] if re.match(r"\d{4}-\d{2}-\d{2}", str(item.get("updated_at") or "")) else None}
    attrs = {k: v for k, v in attrs.items() if v not in (None, "")}
    o = srcmod.create_source(conn, actor, p["id"], item["title"][:300], attrs, passages or [{"heading": "", "body": "(empty)"}],
                             restricted=(sens == "restricted"), reason=f"Ingested from {c['label']}", run_id=rid)
    if same:
        core.create_link(conn, actor, "duplicate_of", o["id"], same["id"], rationale="Identical content hash", reason="Ingestion")
    if sens == "restricted":
        # deny by default: only the workspace owner can read it until someone grants access
        pass
    _item(conn, c, ext, rev, h, o["id"], status, rid, item)
    msg = {"duplicate": f"Imported {o['stable_id']} and linked it as a duplicate of {same['stable_id'] if same else ''}.",
           "conflict": f"Imported {o['stable_id']} as draft: it conflicts with {conflict_with} and needs review.",
           "imported": f"Imported {o['stable_id']} (lifecycle {attrs['lifecycle']})."}[status]
    return {**base, "status": status, "object": o["stable_id"], "message": msg}


def _item(conn, c, ext, rev, h, oid, status, rid, payload):
    execute(conn, """insert into ingest_item(connector_id, external_id, external_revision, content_sha256, object_id, status, attempts, payload, last_run_id)
                     values (:c,:e,:r,:h,:o,:s,1,cast(:p as jsonb),:run)
                     on conflict (connector_id, external_id, external_revision) do update set status=excluded.status,
                       object_id=excluded.object_id, content_sha256=excluded.content_sha256, error_code='', error='',
                       last_run_id=excluded.last_run_id, updated_at=now()""",
            c=c["id"], e=ext, r=rev, h=h, o=oid, s=status, p=jsonb(payload), run=rid)


def retry_failed(conn, actor, connector_id) -> dict:
    """Re-run only the failed items, with the connector's current faults."""
    c, p = load_connector(conn, actor, connector_id, write=True)
    failed = rows(conn, "select payload from ingest_item where connector_id=:c and status='failed'", c=c["id"])
    if not failed:
        return {"run_id": None, "stats": {"seen": 0}, "log": [{"level": "info", "message": "No failed items."}]}
    res = run(conn, actor, connector_id, "replay", [f["payload"] for f in failed])
    # items that now succeeded under another revision key are cleared from the failed queue
    execute(conn, """delete from ingest_item f where f.connector_id=:c and f.status='failed' and exists (
                     select 1 from ingest_item g where g.connector_id=f.connector_id and g.external_id=f.external_id and g.status <> 'failed')""",
            c=c["id"])
    return res


def webhook(conn, actor, project_id, payload: dict) -> dict:
    """Local endpoint for the n8n demonstration workflow. Same contract, same validation, same idempotency."""
    p = core.load_project(conn, actor, project_id, write=True)
    c = row(conn, "select id from ingest_connector where project_id=:p and kind='webhook' limit 1", p=p["id"])
    if not c:
        ensure_connectors(conn, p["id"])
        c = row(conn, "select id from ingest_connector where project_id=:p and kind='webhook' limit 1", p=p["id"])
    items = payload.get("items") if isinstance(payload.get("items"), list) else [payload]
    if len(items) > 200:
        raise ApiError(413, "too_many_items", "At most 200 items per call.")
    return run(conn, actor, c["id"], "sync", items)


def create_folder_connector(conn, actor, project_id, label: str, path: str, include: list[str] | None = None,
                            sensitivity: str = "internal", trust: str = "approved") -> dict:
    """A real connector: reads Markdown and text files from a folder on this machine. Owner only."""
    from .. import folder_source
    p = core.load_project(conn, actor, project_id, write=True)
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Only a workspace owner can connect a folder on this machine.")
    root = folder_source.check_path(path)
    if sensitivity not in ("public", "internal", "restricted"):
        raise ApiError(422, "invalid_sensitivity", "sensitivity is public, internal or restricted")
    cfg = {"path": str(root), "include": include or folder_source.DEFAULT_INCLUDE, "sensitivity": sensitivity,
           "trust": "approved" if trust == "approved" else "reviewed"}
    label = (label or root.name)[:120]
    c = row(conn, """insert into ingest_connector(project_id, kind, label, simulated, config) values (:p,'folder',:l,false,cast(:c as jsonb))
                     on conflict (project_id, kind, label) do update set config=excluded.config returning *""",
            p=p["id"], l=label, c=jsonb(cfg))
    core.audit(conn, actor, p["workspace_id"], p["id"], "create", "connector", c["id"], f"Connected folder {root} as '{label}'")
    return c
