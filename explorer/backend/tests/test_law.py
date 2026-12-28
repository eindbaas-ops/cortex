"""Dutch and EU law: parsing, dates, history, checks and citations. The official services are replaced by small files
in their real formats, so these tests run offline."""
import hashlib
import json

import pytest

from ontology_explorer.core import ApiError
from ontology_explorer.law import bwb, cases, eu, importer, net, query, refs, rules
from test_real_sources import _project

LAW = "BWBR0009999"


def _art(n, since, body, bron="Stb.2000-1", status="goed"):
    return (f'<artikel label="Artikel {n}" inwerking="{since}" bron="{bron}" status="{status}"><kop><label>Artikel</label><nr>{n}</nr></kop>'
            f'{body}<meta-data><jcis><jci versie="1.3"/></jcis></meta-data></artikel>')


def _law(arts, annex="<al>Tabel</al>"):
    return ('<?xml version="1.0" encoding="utf-8"?><toestand><bwb-inputbestand/><wetgeving soort="wet"><intitule status="goed">Wet van de proef</intitule>'
            '<wet-besluit><wettekst><hoofdstuk><kop><label>Hoofdstuk</label><nr>1</nr><titel>Termijnen</titel></kop>' + "".join(arts) +
            f'</hoofdstuk></wettekst><bijlage label="Bijlage" inwerking="2010-01-01"><kop><label>Bijlage</label></kop>{annex}</bijlage></wet-besluit></wetgeving></toestand>').encode()


LEDEN = ('<lid><lidnr>1</lidnr><al>De termijn bedraagt {n} weken, bedoeld in <extref doc="jci1.3:c:BWBR0005537&amp;hoofdstuk=6&amp;artikel=6:7&amp;z=2020-01-01&amp;g=2020-01-01">artikel 6:7 Awb</extref>.</al></lid>'
         '<lid><lidnr>2</lidnr><al>Verzuim:</al><lijst><li><li.nr>a.</li.nr><al>te laat;</al></li><li><li.nr>b.</li.nr><al>onvolledig.</al></li></lijst></lid>')
TABLE = ('<table><tgroup><colspec colname="c1"/><colspec colname="c2"/><thead><row><entry colname="c1"><al>Feit</al></entry><entry colname="c2"><al>Bedrag</al></entry></row></thead>'
         '<tbody><row><entry colname="c1"><al>R 602</al></entry><entry colname="c2"><al>€ 310</al></entry></row></tbody></tgroup></table>')
V = {  # label: (valid_from, valid_to, visible_from, visible_to, xml)
    "2010-01-01_0": ("2010-01-01", "2014-12-31", "2010-01-01", "9999-12-31", _law([_art("1:1", "2005-01-01", "<al>Dit is de proef.</al>"), _art("6", "2010-01-01", LEDEN.format(n="vier")), _art("7", "2010-01-01", "<al>Oud.</al>")], TABLE)),
    "2015-01-01_0": ("2015-01-01", "2019-12-31", "2015-01-01", "2016-02-29", _law([_art("1:1", "2005-01-01", "<al>Dit is de proef.</al>"), _art("6", "2010-01-01", LEDEN.format(n="vier")), _art("7", "2010-01-01", "<al>Oud.</al>")], TABLE)),
    # a retroactive change, published on 1 March 2016 for the days since 1 January 2015
    "2015-01-01_1": ("2015-01-01", "2019-12-31", "2016-03-01", "9999-12-31", _law([_art("1:1", "2005-01-01", "<al>Dit is de proef.</al>"), _art("6", "2015-01-01", LEDEN.format(n="vijf"), "Stb.2016-9"), _art("7", "2010-01-01", "<al>Oud.</al>")], TABLE)),
    "2020-01-01_0": ("2020-01-01", "9999-12-31", "2020-01-01", "9999-12-31", _law([_art("1:1", "2005-01-01", "<al>Dit is de proef.</al>"), _art("6", "2020-01-01", LEDEN.format(n="zes"), "Stb.2019-8"), _art("7", "2020-01-01", "", "Stb.2019-8", "vervallen")], TABLE)),
}
ECLI = "ECLI:NL:GHARL:2026:1"
CASE = f"""<?xml version="1.0"?><open-rechtspraak><rdf:RDF xmlns:rdf="r" xmlns:dcterms="d" xmlns:psi="p"><rdf:Description><dcterms:identifier>{ECLI}</dcterms:identifier>
<dcterms:creator>Gerechtshof Proef</dcterms:creator><dcterms:date>2026-02-03</dcterms:date><psi:zaaknummer>1</psi:zaaknummer><dcterms:subject>Bestuursrecht</dcterms:subject></rdf:Description></rdf:RDF>
<inhoudsindicatie xmlns="http://www.rechtspraak.nl/schema/rechtspraak-1.0"><para>Termijn overschreden.</para></inhoudsindicatie>
<uitspraak xmlns="http://www.rechtspraak.nl/schema/rechtspraak-1.0"><section><title>Overwegingen</title><para>Volgens artikel 6, tweede lid, aanhef en onder a, van de Proefwet is dat te laat.</para></section></uitspraak></open-rechtspraak>""".encode()


class R:
    def __init__(self, content):
        self.content = content
        self.text = content.decode()

    def json(self):
        return json.loads(self.content)


@pytest.fixture
def source(monkeypatch):
    """The official services, with a log of what was downloaded."""
    log = []

    def get(url, params=None, headers=None, missing_ok=False):
        log.append(url)
        if url.endswith("manifest.xml"):
            assert LAW in url
            return R(("<work _latestItem='2010-01-01_0/xml/x.xml'>" + "".join(
                f'<expression label="{k}"><metadata><datum_inwerkingtreding>{a}</datum_inwerkingtreding><einddatum>{b}</einddatum><zichtdatum_start>{c}</zichtdatum_start>'
                f'<zichtdatum_eind>{d}</zichtdatum_eind></metadata><manifestation label="xml"><metadata><hashcode>{hashlib.sha512(x).hexdigest()}</hashcode><size>{len(x)}</size></metadata>'
                f'<item label="{LAW}_{k}.xml" _deleted="false"/></manifestation></expression>' for k, (a, b, c, d, x) in V.items()) + "</work>").encode())
        if url == bwb.SRU:
            return R(f"<r><numberOfRecords>1</numberOfRecords><record><identifier>{LAW}</identifier><title>Wet van de proef</title><type>wet</type></record></r>".encode())
        if url == cases.FIND:
            return R(f"<feed><subtitle>Aantal gevonden ECLI's: 1</subtitle><entry><id>{ECLI}</id></entry></feed>".encode())
        if url == cases.CONTENT:
            return R(CASE)
        for k, v in V.items():
            if f"/{k}/xml/" in url:
                return R(v[4])
        raise AssertionError(url)
    monkeypatch.setattr(net, "get", get)
    monkeypatch.setattr(net, "head_of", lambda url, limit=0: "<x><afkortingen><afkorting>PW</afkorting></afkortingen><citeertitel status='o'>Proefwet</citeertitel></x>")
    return log


def test_references_read_the_way_people_write_them():
    look = {"awb": "BWBR0005537", "wahv": "BWBR0004581"}.get
    f = lambda s: str(refs.parse(s, lambda n: look(n.lower())))
    assert f("Awb 6:7") == f("art. 6:7 Awb") == f("artikel 6:7 van de Awb") == f("bwbr0005537/6:7") == "BWBR0005537/6:7"
    assert f("artikel 4 lid 2 Wahv") == f("artikel 4, lid 2, van de Wahv") == f("BWBR0004581/4/2") == "BWBR0004581/4/2"
    assert f("BWBR0005537/6:7@2020-03-01") == "BWBR0005537/6:7@2020-03-01"
    assert f("32016R0679/15/1/a") == "32016R0679/15/1/a"
    for bad in ("", "Xyz 3", "Awb 6:7@2020-13-01"):
        with pytest.raises(ApiError):
            refs.parse(bad, lambda n: look(n.lower()))


def test_parser_keeps_all_text_and_addresses_every_part():
    units, coverage = bwb.parse(V["2020-01-01_0"][4])
    a = next(u for u in units if u.number == "6")
    assert [(p["ref"], p["label"]) for p in a.parts] == [("1", "1"), ("2", "2"), ("2/a", "a."), ("2/b", "b.")]
    assert a.parts[0]["text"] == "De termijn bedraagt zes weken, bedoeld in artikel 6:7 Awb."
    assert a.refs == [{"ref": "BWBR0005537/6:7", "text": "artikel 6:7 Awb"}] and a.section == "Hoofdstuk 1. Termijnen"
    annex = next(u for u in units if u.kind == "bijlage")
    assert [p["cells"] for p in annex.parts] == [["Feit", "Bedrag"], ["R 602", "€ 310"]] and annex.parts[0]["head"]
    assert coverage == 1.0


def test_an_article_on_a_date(source):
    assert importer.add(LAW)["versions"] == 4
    assert sum("/xml/" in u for u in source) == 1  # only today's text is downloaded up front
    now = query.article("Proefwet 6 lid 1")
    assert "zes weken" in now["text"] and str(now["since"]) == "2020-01-01" and now["version"]["checksum_ok"] is True
    assert now["official_url"].startswith(f"https://wetten.overheid.nl/jci1.3:c:{LAW}&artikel=6&lid=1&z=")
    assert "vijf weken" in query.article("PW 6", on="2018-05-01")["text"]
    # what a reader could know in 2015, before the retroactive change was published
    assert "vier weken" in query.article("PW 6", on="2015-06-01", known_on="2015-06-01")["text"]
    assert "vijf weken" in query.article("PW 6", on="2015-06-01")["text"]
    n = len(source)
    query.article("PW 6", on="2018-05-01")
    assert len(source) == n  # kept, not downloaded again
    for ref, on, code in (("PW 6", "2009-12-31", "no_version_on_date"), ("PW 99", None, "no_article"), ("PW 6 lid 9", None, "no_part")):
        with pytest.raises(ApiError) as e:
            query.article(ref, on=on)
        assert e.value.code == code
    assert query.article("PW 7")["notes"] == ["This article was repealed."]


def test_history_diff_and_check(source):
    h = query.history("PW 6")
    assert h["complete"] and [(str(w["from"]), str(w["to"]), w["published_in"]) for w in h["wordings"]] == [
        ("2020-01-01", "None", "Stb.2019-8"), ("2015-01-01", "2019-12-31", "Stb.2016-9"), ("2010-01-01", "2014-12-31", "Stb.2000-1")]
    assert len(query.history("PW 1:1")["wordings"]) == 1
    d = query.diff("PW 6", "2018-01-01", "2021-01-01")
    assert d["changed"] and [s for s in d["segments"] if s[0] != "same"] == [["old", "vijf"], ["new", "zes"]]
    r = query.check([{"ref": f"{LAW}/6", "quote": "bedraagt zes weken", "checked_on": "2021-01-01"}, {"ref": f"{LAW}/6", "quote": "bedraagt vijf weken"},
                     {"ref": f"{LAW}/6", "checked_on": "2018-01-01"}, {"ref": f"{LAW}/7"}, {"ref": f"{LAW}/8"}, {"ref": f"{LAW}/6", "quote": "zes wek"}])
    assert [x["status"] for x in r["results"]] == ["ok", "quote_missing", "changed", "repealed", "not_found", "quote_missing"] and r["attention"] == 5


def test_parser_keeps_table_titles_notes_and_second_language_titles():
    units, coverage = bwb.parse("""<toestand><wetgeving><verdrag><verdragtekst><kop><label>Bijlage</label><nr>I</nr></kop></verdragtekst>
      <verdragtekst><kop><titel>Preambule</titel><subtitel>Preamble</subtitel></kop><al>Vooraf.</al></verdragtekst>
      <artikel><kop><label>Artikel</label><nr>1</nr></kop><table><title>Grenswaarden<sup>1</sup> voor SO</title>
      <tgroup cols="2"><colspec colname="a"/><colspec colname="b"/><thead><row><entry colname="a">Stof</entry><entry colname="b">Waarde</entry></row></thead>
      <tbody><row><entry colname="a">SO</entry><entry colname="b">10</entry></row></tbody></tgroup><bron><al><sup>1</sup> Per jaar.</al></bron></table></artikel>
      </verdrag></wetgeving></toestand>""".encode())
    assert coverage == 1.0 and any(u.label == "Bijlage I" for u in units) and any(u.heading == "Preambule / Preamble" for u in units)
    p = next(u for u in units if u.number == "1").parts
    assert [x.get("text") or x["cells"] for x in p] == ["Grenswaarden1 voor SO", ["Stof", "Waarde"], ["SO", "10"], "1 Per jaar."]


def test_older_official_numbers_are_accepted():
    from ontology_explorer.law import refs
    assert refs.LAW_ID.match("BWBW7972") and refs.LAW_ID.match("BWBW33099") and not refs.LAW_ID.match("BWBX33099")


def test_a_rejected_search_is_an_error_and_not_an_empty_answer():
    with pytest.raises(ApiError):
        bwb._records(b"<r><diagnostics><diagnostic><uri>info:srw/diagnostic/1/16</uri></diagnostic></diagnostics></r>")


def test_reread_repairs_versions_with_missing_text(source):
    importer.add(LAW)
    with importer.store.tx() as c:
        importer.execute(c, "update expression set coverage=0.5 where regulation_id=:r and loaded_at is not null", r=LAW)
    r = importer.reread(say=lambda s: None)
    assert r["read_again"] >= 1 and r["still_below"] == r["failed"] == 0


def test_half_written_compounds_are_searchable():
    from ontology_explorer.law.units import compounds
    assert "bezwaarschrift" in compounds("het indienen van een bezwaar- of beroepschrift bedraagt").split()
    assert compounds("zes weken - of langer") == ""


def test_damaged_download_is_refused(source, monkeypatch):
    importer.register(LAW)
    good = V["2015-01-01_0"]
    monkeypatch.setitem(V, "2015-01-01_0", (*good[:4], good[4].replace(b"proef", b"PROEF")))
    with importer.store.tx() as c:
        i = importer.scalar(c, "select id from expression where regulation_id=:r and label='2015-01-01_0'", r=LAW)
        importer.execute(c, "update expression set loaded_at=null where id=:i", i=i)
    with pytest.raises(ApiError) as e:
        importer.load(i)
    assert e.value.code == "checksum"


def test_decisions_are_linked_to_articles(source):
    names = {"Awb": "BWBR0005537", "Algemene wet bestuursrecht": "BWBR0005537", "Wahv": "BWBR0004581"}
    pat = cases.names_pattern(names)
    f = lambda s: sorted(cases.cited(s, names, pat))
    assert f("de artikelen 6:7 en 6:9 van de Algemene wet bestuursrecht") == [("BWBR0005537", "6:7"), ("BWBR0005537", "6:9")]
    assert f("artikelen 13, derde lid, en 14 van de Wahv") == [("BWBR0004581", "13"), ("BWBR0004581", "14")]
    assert f("artikel 3, lid 2, van de Wahv") == [("BWBR0004581", "3")]
    assert f("artikel 6 van het EVRM en de Awb") == [] and f("artikel 6 is niet van toepassing. De Awb wel") == []
    r = importer.import_cases("2026-02-01", "2026-02-28")
    assert r["loaded"] == 1 and importer.import_cases("2026-02-01", "2026-02-28")["loaded"] == 0
    d = query.decisions("PW 6")
    assert d["total"] == 1 and d["decisions"][0]["origin"] == "text" and "tweede lid" in d["decisions"][0]["quote"]


def test_eu_formex_and_versions(monkeypatch):
    units, cov = eu.parse_formex(["""<ACT><PREAMBLE><GR.CONSID><CONSID><NP><NO.P>(1)</NO.P><TXT>Overweging een.</TXT></NP></CONSID></GR.CONSID></PREAMBLE><ENACTING.TERMS>
      <DIVISION><TITLE><TI><P>HOOFDSTUK I</P></TI><STI><P>Rechten</P></STI></TITLE><ARTICLE IDENTIFIER="015"><TI.ART>Artikel 15</TI.ART><STI.ART>Inzage</STI.ART><PARAG IDENTIFIER="015.001">
      <NO.PARAG>1.</NO.PARAG><ALINEA><P>Recht op:</P><LIST TYPE="alpha"><ITEM><NP><NO.P>a)</NO.P><TXT>de doelen;</TXT></NP></ITEM></LIST></ALINEA></PARAG></ARTICLE></DIVISION></ENACTING.TERMS></ACT>""".encode()])
    a = next(u for u in units if u.kind == "artikel")
    assert (a.number, a.heading, a.section) == ("15", "Inzage", "HOOFDSTUK I. Rechten")
    assert [(p["ref"], p["text"]) for p in a.parts] == [("1", "Recht op:"), ("1/a", "de doelen;")]
    assert units[0].number == "overweging:1" and cov == 1.0
    monkeypatch.setattr(eu, "sparql", lambda q: [{"c": "02004R0261-20271023"}, {"c": "02004R0261-20050217"}])
    v = eu.versions("32004R0261", {"_force": ["2005-02-17"], "_end": "9999-12-31", "notes": {}})
    assert [(x["label"], x["valid_from"], x["valid_to"], x["authentic"]) for x in v] == [
        ("32004R0261", "2005-02-17", "2005-02-16", True), ("02004R0261-20050217", "2005-02-17", "2027-10-22", False), ("02004R0261-20271023", "2027-10-23", "9999-12-31", False)]


def test_api_mcp_and_use_in_a_project(client, source, tmp_path, monkeypatch):
    assert client.get("/api/law/article", params={"ref": "PW 6", "on": "2018-05-01"}).json()["ref_on"] == f"{LAW}/6@2018-05-01"
    assert client.get("/api/law/article", params={"ref": "PW 99"}).status_code == 404
    s = client.get("/api/law/search", params={"q": "termijn verzuim"}).json()
    assert s["articles"][0]["ref"] == f"{LAW}/6" and "[[" in s["articles"][0]["snippet"]
    assert client.get("/api/law/search", params={"q": "vijf weken", "on": "2018-01-01"}).json()["articles"][0]["ref"] == f"{LAW}/6"
    assert client.get("/api/law/contents", params={"law": "PW"}).json()["versions"]["known"] == 4
    # as a source in a project: added once, then revised when the text differs
    pid = _project(client, "LAWP")
    old = client.post(f"/api/projects/{pid}/law-source", json={"ref": "PW 6", "on": "2018-05-01"}).json()
    assert old["status"] == "added"
    assert client.post(f"/api/projects/{pid}/law-source", json={"ref": "PW 6", "on": "2018-05-01"}).json()["status"] == "already_there"
    new = client.post(f"/api/projects/{pid}/law-source", json={"ref": "PW 6"}).json()
    assert new["status"] == "updated" and new["source"] == old["source"]
    o = client.get(f"/api/objects/{new['source_id']}").json()
    assert o["attributes"]["source_system"] == "law" and o["attributes"]["external_id"] == f"{LAW}/6" and "effective_to" not in {k for k, v in o["attributes"].items() if v}
    # rules that already exist on this machine are pointed at, not copied
    (tmp_path / "x.yaml").write_text(f"bwb_id: {LAW}\nvalid_from: '2020-01-01'\narticles:\n  - number: '1:1'\n    text: a\n  - number: '6'\n    machine_readable:\n      x: 1\n")
    monkeypatch.setenv("EXPLORER_RULES_DIR", str(tmp_path))
    assert client.get("/api/law/article", params={"ref": "PW 6"}).json()["rules"] == [{"file": "x.yaml", "valid_from": "2020-01-01"}]
    assert rules.for_article(LAW, "1:1") == []
    from ontology_explorer import core
    from ontology_explorer.db import tx
    from ontology_explorer.lab import mcp
    with tx() as c:
        me = core.get_actor(c, "ramon")
        assert "zes weken" in mcp.call_tool(c, me, "law_article", {"ref": "PW 6"})["text"]
        assert mcp.call_tool(c, me, "law_check", {"items": [{"ref": "PW 6", "quote": "zes weken"}]})["attention"] == 0


def test_practice_personas_cannot_add_laws(client, source):
    sim = next(u["handle"] for u in client.get("/api/session").json()["users"] if u.get("simulated"))
    assert client.post("/api/law/laws", json={"law": LAW}, headers={"X-Explorer-Actor": sim}).status_code == 403
    assert client.post("/api/law/laws", json={"law": "../etc"}).status_code == 422
