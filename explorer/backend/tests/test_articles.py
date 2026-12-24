"""Linking a news article (title and address only) to a concept, as the CORTEX hub's sidebar does."""
from test_real_sources import _project


def test_link_article_reuses_the_source_and_never_stores_text(client):
    pid = _project(client, "NEWS")
    r = client.post(f"/api/projects/{pid}/link-article", json={"title": "Who certifies the certifier?", "url": "https://example.org/a",
                                                               "new_concept": "Certification without a certifier"})
    assert r.status_code == 200, r.text
    d = r.json()
    assert d["source_reused"] is False and d["already_linked"] is False
    again = client.post(f"/api/projects/{pid}/link-article", json={"title": "x", "url": "https://example.org/a", "concept_id": d["concept_id"]}).json()
    assert again["source"] == d["source"] and again["source_reused"] and again["already_linked"]
    src = client.get(f"/api/objects/{d['source_id']}").json()
    assert src["attributes"]["source_system"] == "web" and src["attributes"]["verification"] == "unverified"
    assert src["title"] == "Who certifies the certifier?"
    links = client.get(f"/api/projects/{pid}/graph").json()["links"]
    assert any(l["type_key"] == "classified_as" and l["source_id"] == d["source_id"] and l["target_id"] == d["concept_id"] for l in links)
    for bad in ("javascript:alert(1)", "file:///etc/passwd", "ftp://x/y", "not a url"):
        assert client.post(f"/api/projects/{pid}/link-article", json={"url": bad, "concept_id": d["concept_id"]}).status_code == 422
