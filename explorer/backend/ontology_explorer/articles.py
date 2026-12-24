"""Link a news article to a concept: the CORTEX news hub opens #/link-article in its sidebar, Ramon picks a concept.

Only the article's title and address come in. The article becomes (or reuses) a source in the chosen project with
source_system 'web', locator = the URL and verification 'unverified', without passages: nothing of its text is
stored. The source is then classified_as the concept. The person confirms in the Explorer; CORTEX calls no API.
"""
from __future__ import annotations

from urllib.parse import urlparse

from . import core
from .core import ApiError
from .db import row


def link(conn, actor, project_id, title: str, url: str, concept_id: str | None = None, new_concept: str | None = None) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    u = urlparse((url or "").strip())
    if u.scheme not in ("http", "https") or not u.netloc or len(url) > 2000:
        raise ApiError(422, "bad_url", "Only http and https links can be linked.")
    url = url.strip()
    title = " ".join((title or "").split())[:300] or u.netloc
    if new_concept and new_concept.strip():
        concept = core.create_object(conn, actor, p["id"], "concept", new_concept.strip()[:300],
                                     {"facet": "general", "pref_label_en": new_concept.strip()[:300]},
                                     reason="Created while linking an article")
    else:
        concept = row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.id=cast(:i as uuid) and o.project_id=:p
                                and o.type_key='concept' and o.retired_at is null""", i=str(concept_id or ""), p=p["id"])
        if not concept:
            raise ApiError(404, "not_found", "Pick a concept in this project.")
    src = row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='source'
                        and o.retired_at is null and o.attributes->>'locator'=:l order by o.created_at limit 1""", p=p["id"], l=url)
    reused = bool(src)
    if not src:
        src = core.create_object(conn, actor, p["id"], "source", title, {
            "source_system": "web", "locator": url, "verification": "unverified", "doc_type": "article",
            "origin_system": u.netloc}, reason="Linked from the CORTEX news hub")
    existing = row(conn, """select id from design_link where type_key='classified_as' and source_id=:s and target_id=:t
                            and retired_at is null""", s=src["id"], t=concept["id"])
    if not existing:
        core.create_link(conn, actor, "classified_as", src["id"], concept["id"], "confirmed",
                         "Linked from the news hub.", reason="Linked from the CORTEX news hub")
    return {"source": src["stable_id"], "source_id": str(src["id"]), "source_reused": reused,
            "concept": concept["stable_id"], "concept_id": str(concept["id"]), "concept_title": concept["title"],
            "project": p["key"], "project_id": str(p["id"]), "already_linked": bool(existing)}
