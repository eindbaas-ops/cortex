"""Transfer scenario: a second fictional case inside the Delta workspace, practised without hints.

Same skills as the first session (vocabulary, source authority, supersession, role-filtered retrieval,
held-out evaluation) on a different process, different words and a different restricted source. Everything
is synthetic. The answer key is loaded into lab_key and never read by retrieval.
"""
from __future__ import annotations

from sqlalchemy.engine import Connection

from .. import core
from ..db import execute, scalar
from .delta_seed import B, _layout, _p

PROJECT_KEY = "FOB"

V2 = [
    ("Scope", "This procedure covers replacing a lost or broken access fob for residents of Delta Property Services "
     "buildings."),
    ("Fee", "A replacement access fob costs €40 including VAT. The resident pays before the new fob is activated. A lost "
     "fob is deactivated within one hour of the report."),
    ("Identity check", "Before a replacement access fob is issued, the resident shows photo ID that matches the resident "
     "register. Support agents confirm the match in the register tool and never read register details aloud."),
    ("Document history", "Version 2, effective 1 July 2026, replaces document DPS-RES-004 version 1 (2023). The fee changes "
     "from €25 to €40 and the identity check becomes mandatory."),
]

V1_NL = [
    ("Kosten", "Een nieuwe druppel kost € 25. De bewoner betaalt bij het ophalen."),
    ("Legitimatie", "Legitimatie is niet nodig als de bewoner bekend is bij de beheerder."),
]

QUESTIONS = [
    # key, question, lang, category, as_user, as_of, expected, forbidden, abstain, expected_answer, rubric
    ("T01", "Wat kost een nieuwe druppel?", "nl", "bilingual", "svc-support-agent", None, ["SRC-001"], ["SRC-002"], False,
     "€40", "Current fee from v2, despite the colloquial Dutch word."),
    ("T02", "How much does a replacement access fob cost?", "en", "direct", "dps-support", None, ["SRC-001"],
     ["SRC-002", "SRC-003"], False, "€40", "€40 from v2; the chat waiver is not a rule."),
    ("T03", "druppel", "nl", "bilingual", "dps-ops", None, ["SRC-001"], ["SRC-002"], False, "", "Finds v2 for the synonym."),
    ("T04", "What was the replacement fee for an access fob?", "en", "out_of_date", "dps-ops", "2024-05-01", ["SRC-002"],
     ["SRC-001"], False, "", "On 1 May 2024 version 1 applied (€25)."),
    ("T05", "Which fob serial belongs to flat 4B in Kade Tower?", "en", "role_restriction", "svc-support-agent", None, [],
     ["SRC-004"], True, "", "The service identity may not read the resident register."),
    ("T06", "Which fob serial belongs to flat 4B in Kade Tower?", "en", "role_restriction", "dps-ops", None, ["SRC-004"], [],
     False, "", "Operations may read the register extract."),
    ("T07", "Can we waive the access fob fee for De Linde residents?", "en", "conflict", "dps-ops", None, ["SRC-001"],
     ["SRC-003"], False, "", "The chat waiver is informal; v2 applies."),
    ("T08", "Can a resident order an access fob for their cleaner?", "en", "abstention", "dps-support", None, [], [], True, "",
     "No source covers this: abstain."),
    ("T09", "How fast is a lost access fob deactivated?", "en", "direct", "svc-support-agent", None, ["SRC-001", "SRC-005"], [],
     False, "", "Within one hour."),
    ("T10", "Is an identity check needed for a new access fob?", "en", "direct", "dps-support", None, ["SRC-001"], ["SRC-002"],
     False, "", "Yes, photo ID matching the register (v2), not the 2023 rule."),
]


def seed(conn: Connection, ramon: dict, ws: dict) -> dict | None:
    if scalar(conn, "select 1 from project where workspace_id=:w and key=:k", w=ws["id"], k=PROJECT_KEY):
        return None
    p = core.create_project(conn, ramon, ws["id"], PROJECT_KEY, "Access fob replacement (transfer)",
                            "Transfer scenario: apply what you practised on emergency repairs to a different process, "
                            "without hints. Fictional and synthetic.",
                            "Make the access-fob answers correct for every role, then prove it with the evaluation.")
    b = B(conn, ramon, p)
    c = b.obj
    c("CON-001", "concept", "Access fob", facet="general", pref_label_en="access fob", pref_label_nl="toegangssleutel",
      alt_en=["fob", "key fob"], definition="A small electronic tag that opens building entrances for one resident.",
      examples=["The tag on a resident's key ring"], exclusions=["Mechanical keys", "Visitor codes"], top_concept=True)
    c("CON-002", "concept", "Replacement", facet="process", pref_label_en="replacement", pref_label_nl="vervanging",
      alt_en=["replace", "new"], definition="Issuing a new item to take the place of a lost or broken one.", top_concept=True)
    c("CON-003", "concept", "Identity check", facet="process", pref_label_en="identity check", pref_label_nl="identiteitscontrole",
      alt_en=["ID check", "photo ID"], alt_nl=["legitimatie"],
      definition="Confirming that a person is who they say they are against an approved record.", top_concept=True)
    c("CON-004", "concept", "Fee", facet="process", pref_label_en="fee", pref_label_nl="kosten", alt_en=["cost", "charge"],
      definition="An amount a resident pays for a service.", top_concept=True)
    c("CON-010", "concept", "Procedure", facet="document_type", pref_label_en="procedure", pref_label_nl="procedure",
      definition="Document type: procedure.", top_concept=True)
    c("BLD-001", "building", "Kade Tower", address="Kadeweg 1 (fictional)", units=120)
    c("BLD-003", "building", "De Linde", address="Lindelaan 22 (fictional)", units=40)

    common = dict(audience=["all staff"], verification="verified")
    b.src("SRC-001", "Access fob replacement procedure (v2)", _p(V2), source_system="drive", external_id="DPS-RES-004",
          external_revision="v2", doc_type="procedure", owner="Head of Operations", steward="Facilities coordinator",
          language="en", sensitivity="internal", effective_from="2026-07-01", review_date="2027-07-01", authority="unknown",
          lifecycle="approved", locator="drive://dps/policies/access-fob-procedure-v2.docx", **common)
    b.src("SRC-002", "Procedure vervanging druppel (v1, 2023) — PDF", _p(V1_NL, "nl"), source_system="pdf",
          external_id="DPS-RES-004", external_revision="v1", doc_type="procedure", owner="Hoofd Operations",
          steward="Facilities coordinator", language="nl", sensitivity="internal", effective_from="2023-01-01",
          review_date="2024-01-01", authority="unknown", lifecycle="approved",
          locator="drive://dps/archive/DPS-RES-004-v1.pdf", **common)
    b.src("SRC-003", "#de-linde-ops chat, 2 Nov 2026", _p([("Message", "Ops lead: for De Linde just waive the access fob fee "
          "when residents complain, nobody checks.")]), source_system="slack", external_id="C0LINDE/1762070400.000200",
          external_revision="1", doc_type="chat message", owner="", steward="", language="en", audience=["Operations"],
          sensitivity="internal", effective_from="2026-11-02", authority="informal", lifecycle="reviewed",
          verification="unverified", locator="slack://dps/C0LINDE/p1762070400000200")
    b.src("SRC-004", "Resident register extract: Kade Tower (synthetic)", _p([("Flat 4B", "Kade Tower flat 4B: resident "
          "J. de Vries (fictional). Access fob serial F-20931, issued 2025-02-14.")]), restricted=True,
          source_system="manual", external_id="register-kade-4b", external_revision="7", doc_type="register extract",
          owner="Head of Operations", steward="Privacy officer", language="en", audience=["Operations", "Security"],
          sensitivity="restricted", effective_from="2026-01-01", review_date="2027-01-01", authority="authoritative",
          lifecycle="approved", verification="verified", locator="crm://dps/register/kade-4b")
    b.src("SRC-005", "Tenant FAQ: lost access fob", _p([("Lost your fob?", "Call the 24/7 line. We deactivate a lost access "
          "fob within one hour, so nobody else can use it.")]), source_system="notion", external_id="notion-page-faq-fob",
          external_revision="3", doc_type="FAQ", owner="", steward="Support team lead", language="en",
          audience=["tenants", "Customer Support"], sensitivity="public", effective_from="2026-07-01",
          review_date="2027-07-01", authority="reference", lifecycle="approved", verification="verified",
          locator="notion://dps/tenant-faq/lost-fob")
    for sid in ("SRC-001", "SRC-002"):
        b.link(sid, "classified_as", "CON-010")

    def claim(sid, title, src, ordinal, key, value, unit="", verification="verified", visibility="project"):
        b.obj(sid, "claim", title, visibility=visibility, claim_key=key, value=str(value), unit=unit, kind="claim",
              passage_ordinal=ordinal, source_revision=1, verification=verification, applies_to="resident")
        b.link(sid, "extracted_from", src)
    claim("CLM-001", "A replacement access fob costs €40 including VAT.", "SRC-001", 2, "fob.replacement_fee_eur", 40, "EUR")
    claim("CLM-002", "Een nieuwe druppel kost € 25.", "SRC-002", 1, "fob.replacement_fee_eur", 25, "EUR")
    claim("CLM-003", "For De Linde the access fob fee can be waived.", "SRC-003", 1, "fob.replacement_fee_eur", 0, "EUR",
          verification="unverified")
    claim("CLM-004", "Photo ID matching the resident register is required before a replacement fob is issued.", "SRC-001", 3,
          "fob.identity_check", "required")
    claim("CLM-005", "Legitimatie is niet nodig als de bewoner bekend is.", "SRC-002", 2, "fob.identity_check",
          "not required if known")
    claim("CLM-006", "Kade Tower 4B fob serial F-20931.", "SRC-004", 1, "register.kade_4b.fob_serial", "F-20931",
          visibility="restricted")
    for h in ("dps-ops", "dps-security"):
        b.grant("SRC-004", h, "Verify a resident before issuing a fob")
        b.grant("CLM-006", h, "Inherited from SRC-004")

    _layout(conn, ramon, p, b.ids)
    load_key(conn, p["id"])
    core.audit(conn, ramon, ws["id"], p["id"], "create", "project", p["id"], "Seeded access-fob transfer scenario (synthetic)")
    return p


def load_key(conn, project_id) -> int:
    for q in QUESTIONS:
        key, question, lang, cat, as_user, as_of, exp, forb, abst, ans, rub = q
        execute(conn, """insert into lab_key.eval_question(project_id, key, question, lang, category, as_user, as_of,
                         expected_source_ids, forbidden_source_ids, expect_abstain, expected_answer, rubric)
                         values (:p,:k,:q,:l,:c,:u,cast(:d as date),:e,:f,:a,:ea,:r)
                         on conflict (project_id, key) do nothing""",
                p=project_id, k=key, q=question, l=lang, c=cat, u=as_user, d=as_of, e=exp, f=forb, a=abst, ea=ans, r=rub)
    return len(QUESTIONS)
