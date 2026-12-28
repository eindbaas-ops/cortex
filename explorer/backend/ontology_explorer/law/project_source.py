"""Use a provision in a project: it becomes an ordinary source, so requirements, claims and rules can cite it."""
from __future__ import annotations

from .. import core
from ..core import ApiError
from ..db import row
from ..lab import sources
from . import query


def attach(conn, actor, project_id, ref: str, on: str | None = None) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    a = query.article(ref, on=on)
    law = a["law"]
    title = " ".join(x for x in (a["label"], "·" if a["heading"] else "", a["heading"]) if x) + f" ({law['abbreviation'] or law['name']})"
    passages, buf = [], []
    def flush():
        if buf:
            passages.append({"locator": a["label"], "heading": a["heading"], "body": "\n".join(buf), "lang": "nl"})
            buf.clear()
    for line in a["text"].split("\n"):
        if buf and sum(map(len, buf)) + len(line) > 3000:
            flush()
        buf.append(line)
    flush()
    if not passages:
        raise ApiError(422, "no_text", "This provision has no text to use, for example because it was repealed.")
    attrs = {"source_system": "law", "external_id": a["ref"], "external_revision": a["version"]["label"], "doc_type": "law",
             "owner": "EU Publications Office" if law["system"] == "celex" else "Overheid.nl", "language": "nl", "sensitivity": "public",
             "effective_from": str(a["since"] or a["version"]["valid_from"]),
             "authority": "authoritative" if a["version"]["authentic"] else "reference", "lifecycle": "approved",
             "verification": "verified", "locator": a["official_url"]}
    end = str(a["version"]["valid_to"]) if a["version"]["valid_to"] else None  # None clears an earlier end date
    old = row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='source' and o.retired_at is null
                        and o.attributes->>'source_system'='law' and o.attributes->>'external_id'=:r limit 1""", p=p["id"], r=a["ref"])
    if old:
        same = old["attributes"].get("content_sha256") == sources.passage_hash(passages)
        if not same:
            old = sources.revise_source(conn, actor, old["id"], old["lock_version"], {"title": title[:300], "attributes": attrs | {"effective_to": end}}, passages,
                                        f"Text as it stood on {a['on']}, from the official source")
        return {"source": old["stable_id"], "source_id": str(old["id"]), "project": p["key"], "project_id": str(p["id"]), "status": "already_there" if same else "updated"}
    o = sources.create_source(conn, actor, p["id"], title[:300], attrs | ({"effective_to": end} if end else {}), passages, reason="Added from the law database")
    return {"source": o["stable_id"], "source_id": str(o["id"]), "project": p["key"], "project_id": str(p["id"]), "status": "added"}
