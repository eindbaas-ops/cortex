"""Delta Property Services: a fictional, synthetic case study for practising context engineering.

Everything here is invented. Rules, thresholds, names, buildings and suppliers are fictional and make no
legal or procurement claim. The seed is deterministic: the same code produces the same records, and
`reset` removes and rebuilds only this demonstration workspace.

The answer key (expected sources and answers) lives in delta_key.py and is loaded into the separate
lab_key schema, which retrieval never reads.
"""
from __future__ import annotations

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import execute, row, rows, scalar
from . import sources as srcmod

SLUG = "example-delta"
PROJECT_KEY = "DPS"
FICTION = "Fictional case for practice. Synthetic content; not a real organisation or rule."

PERSONAS = [
    # handle, display name, kind, role label, workspace role
    ("dps-ops", "Operations persona (simulated)", "person", "Operations · property manager", "editor"),
    ("dps-finance", "Finance persona (simulated)", "person", "Finance · controller", "viewer"),
    ("dps-support", "Customer Support persona (simulated)", "person", "Customer Support · agent", "viewer"),
    ("dps-it", "IT persona (simulated)", "person", "IT · administrator", "viewer"),
    ("dps-security", "Security persona (simulated)", "person", "Security · officer", "viewer"),
    ("dps-legal", "Legal persona (simulated)", "person", "Legal · counsel", "viewer"),
    ("svc-support-agent", "Support assistant agent (service identity, simulated)", "service",
     "Service identity · answers tenant questions", "viewer"),
]

V3 = [
    ("Purpose and scope", "This procedure applies to emergency repairs in all Delta Property Services buildings. An emergency "
     "repair is work that must start within 24 hours to prevent danger to people, serious damage to the building, or the "
     "loss of an essential service such as water, heating or power."),
    ("Authorisation limits", "A property manager may authorise an emergency repair up to €5,000 including VAT per incident. "
     "Above €5,000 the regional director must approve before work starts. If there is immediate danger to life, the "
     "property manager may proceed and must inform the regional director within 4 hours."),
    ("Supporting evidence", "Every emergency repair needs: (1) the ticket number of the maintenance request, (2) photos of the "
     "damage taken before work starts, (3) a written quote or the supplier's emergency call-out form, and (4) a completion "
     "report from the supplier within 48 hours. Repairs above €2,500 also need a second quote within five working days, "
     "unless a framework supplier did the work."),
    ("Suppliers", "Use a framework supplier where one is available. Framework rates are listed in procurement appendix B, "
     "which is restricted to Operations, Finance and Legal."),
    ("Document history", "Version 3, effective 1 September 2026, replaces document DPS-OPS-017 version 2 (2024). The property "
     "manager limit changes from €2,500 to €5,000 and a completion report becomes mandatory."),
]

V2_NL = [
    ("Doel", "Deze procedure geldt voor spoedreparaties in gebouwen van Delta Property Services. Een spoedreparatie is werk "
     "dat binnen 24 uur moet starten om gevaar of ernstige schade te voorkomen."),
    ("Bevoegdheid", "De property manager mag een spoedreparatie goedkeuren tot € 2.500 inclusief btw. Boven € 2.500 is vooraf "
     "akkoord van de regiodirecteur nodig."),
    ("Bewijs", "Leg het meldingsnummer vast en maak foto's van de schade. Een offerte is gewenst maar bij spoed niet verplicht."),
]


def _p(items, lang="en"):
    return [{"heading": h, "body": b, "lang": lang} for h, b in items]


def ensure_personas(conn: Connection, ws: dict) -> dict:
    out = {}
    for handle, name, kind, label, role in PERSONAS:
        execute(conn, """insert into app_user(handle, display_name, kind, simulated, role_label) values (:h,:n,:k,true,:l)
                         on conflict (handle) do update set display_name=excluded.display_name, kind=excluded.kind,
                         simulated=true, role_label=excluded.role_label""", h=handle, n=name, k=kind, l=label)
        u = row(conn, "select id, handle, display_name from app_user where handle=:h", h=handle)
        execute(conn, "insert into membership(workspace_id, user_id, role) values (:w,:u,:r) on conflict do nothing",
                w=ws["id"], u=u["id"], r=role)
        out[handle] = u
    return out


class B:
    def __init__(self, conn, actor, p):
        self.conn, self.actor, self.p, self.ids = conn, actor, p, {}

    def obj(self, sid, type_key, title, status="open", visibility="project", owner="", **attrs):
        o = core.create_object(self.conn, self.actor, self.p["id"], type_key, title, attrs, status=status, stable_id=sid,
                               visibility=visibility, owner_label=owner, reason="Seeded case (synthetic)", is_example=True)
        self.ids[sid] = o["id"]
        return o

    def src(self, sid, title, passages, restricted=False, **attrs):
        attrs.setdefault("fixture", True)
        o = srcmod.create_source(self.conn, self.actor, self.p["id"], title, attrs, passages, stable_id=sid,
                                 restricted=restricted, reason="Seeded case (synthetic)", is_example=True)
        self.ids[sid] = o["id"]
        return o

    def link(self, s, t, d, confidence="confirmed", rationale=""):
        return core.create_link(self.conn, self.actor, t, self.ids[s], self.ids[d], confidence, rationale,
                                reason="Seeded case (synthetic)")

    def grant(self, sid, handle, purpose):
        u = row(self.conn, "select id from app_user where handle=:h", h=handle)
        execute(self.conn, "insert into object_grant(object_id, user_id, purpose, granted_by) values (:o,:u,:p,:a)",
                o=self.ids[sid], u=u["id"], p=purpose, a=self.actor["id"])


def seed(conn: Connection, ramon: dict) -> dict:
    execute(conn, "insert into workspace(slug, name, kind, is_example) values (:s,:n,'client',true) on conflict (slug) do nothing",
            s=SLUG, n="Delta Property Services (fictional)")
    ws = row(conn, "select * from workspace where slug=:s", s=SLUG)
    execute(conn, "insert into membership(workspace_id, user_id, role) values (:w,:u,'owner') on conflict do nothing",
            w=ws["id"], u=ramon["id"])
    ensure_personas(conn, ws)
    from . import transfer_seed
    transfer_seed.seed(conn, ramon, ws)
    if scalar(conn, "select 1 from project where workspace_id=:w and key=:k", w=ws["id"], k=PROJECT_KEY):
        return ws
    p = core.create_project(conn, ramon, ws["id"], PROJECT_KEY, "Emergency repair knowledge",
                            "Practise context engineering on one continuous, fictional case: who may authorise an "
                            "emergency repair, on what evidence, and what each role and agent may retrieve.",
                            "Continue practice: find the authoritative emergency-repair rule.")
    b = B(conn, ramon, p)

    # ---------------- vocabulary (facets: process, document type, building type, sensitivity)
    c = b.obj
    c("CON-004", "concept", "Maintenance", facet="process", pref_label_en="maintenance", pref_label_nl="onderhoud",
      definition="Work to keep a building and its installations in working order.", top_concept=True)
    c("CON-002", "concept", "Repair", facet="process", pref_label_en="repair", pref_label_nl="reparatie",
      definition="Work that restores something broken or damaged.", examples=["Replacing a broken window"])
    c("CON-001", "concept", "Emergency repair", facet="process", pref_label_en="emergency repair", pref_label_nl="noodreparatie",
      definition="A repair that must start within 24 hours to prevent danger, serious damage or loss of an essential service.",
      examples=["Burst water pipe", "No heating in winter", "Power failure in a residential block"],
      exclusions=["Planned maintenance", "Cosmetic damage", "A lift outage when another lift works"])
    c("CON-008", "concept", "Urgent repair", facet="process", pref_label_en="urgent repair", pref_label_nl="dringende reparatie",
      definition="Repair needed soon.")
    c("CON-003", "concept", "Incident", facet="process", pref_label_en="incident", pref_label_nl="incident",
      definition="An event that disrupts service or causes harm. It may or may not need a repair.", top_concept=True)
    c("CON-006", "concept", "Security incident", facet="process", pref_label_en="security incident",
      pref_label_nl="beveiligingsincident", alt_nl=["melding"],
      definition="Attempted or actual unauthorised access, theft or damage by a person.")
    c("CON-005", "concept", "Maintenance request", facet="process", pref_label_en="maintenance request",
      pref_label_nl="onderhoudsverzoek", alt_nl=["melding"], alt_en=["ticket"],
      definition="A request from a tenant or staff member to fix or check something.")
    c("CON-007", "concept", "Work order", facet="process", pref_label_en="work order", pref_label_nl="werkorder",
      definition="An instruction to a supplier to carry out specific work.", top_concept=True)
    c("CON-009", "concept", "Authorisation", facet="process", pref_label_en="authorisation", pref_label_nl="goedkeuring",
      alt_en=["authorise", "approve", "approval", "sign off"], alt_nl=["goedkeuren", "akkoord"],
      definition="Permission from a role with the authority to let work or spending go ahead.", top_concept=True)
    c("CON-040", "concept", "Call-out charge", facet="process", pref_label_en="call-out charge", pref_label_nl="voorrijkosten",
      definition="Fixed charge a supplier makes for attending.")
    for sid, en, nl in [("CON-010", "procedure", "procedure"), ("CON-011", "policy", "beleid"), ("CON-012", "FAQ", "veelgestelde vragen"),
                        ("CON-013", "chat message", "chatbericht"), ("CON-014", "call transcript", "gesprekstranscript"),
                        ("CON-015", "ticket record", "ticketregistratie")]:
        c(sid, "concept", en[0].upper() + en[1:], facet="document_type", pref_label_en=en, pref_label_nl=nl, top_concept=True,
          definition=f"Document type: {en}.")
    for sid, en, nl in [("CON-020", "residential building", "woongebouw"), ("CON-021", "commercial building", "bedrijfspand"),
                        ("CON-022", "mixed-use building", "gebouw met gemengd gebruik")]:
        c(sid, "concept", en[0].upper() + en[1:], facet="building_type", pref_label_en=en, pref_label_nl=nl, top_concept=True,
          definition=f"Building type: {en}.")
    for sid, en, nl in [("CON-030", "public", "openbaar"), ("CON-031", "internal", "intern"), ("CON-032", "restricted", "vertrouwelijk")]:
        c(sid, "concept", en[0].upper() + en[1:], facet="sensitivity", pref_label_en=en, pref_label_nl=nl, top_concept=True,
          definition=f"Sensitivity level: {en}.")
    b.link("CON-001", "broader", "CON-002")
    b.link("CON-002", "broader", "CON-004")
    b.link("CON-004", "broader", "CON-002", rationale="Imported from the old intranet menu.")  # deliberate cycle
    b.link("CON-006", "broader", "CON-003")
    b.link("CON-005", "broader", "CON-004")
    b.link("CON-008", "broader", "CON-002")
    b.link("CON-001", "related", "CON-003")

    # ---------------- roles and ontology objects
    roles = [("ROLE-001", "Property manager", "Operations"), ("ROLE-002", "Regional director", "Operations"),
             ("ROLE-003", "Finance controller", "Finance"), ("ROLE-004", "Support agent", "Customer Support"),
             ("ROLE-005", "Head of Operations", "Operations"), ("ROLE-006", "Facilities coordinator", "Operations"),
             ("ROLE-007", "Security officer", "Security"), ("ROLE-008", "Legal counsel", "Legal"),
             ("ROLE-009", "IT administrator", "IT")]
    for sid, t, dep in roles:
        c(sid, "role", t, department=dep)
    c("BLD-001", "building", "Kade Tower", address="Kadeweg 1 (fictional)", units=120)
    c("BLD-002", "building", "Havenpoort Offices", address="Havenpoort 8 (fictional)", units=14)
    c("BLD-003", "building", "De Linde", address="Lindelaan 22 (fictional)", units=40)
    c("BLD-004", "building", "Kade Tower, block B", address="Kadeweg 1B (fictional)", units=60)
    b.link("BLD-004", "part_of", "BLD-001")
    b.link("BLD-001", "classified_as", "CON-020")
    b.link("BLD-002", "classified_as", "CON-021")
    b.link("BLD-003", "classified_as", "CON-022")
    c("SUP-001", "supplier", "FixIt Loodgieters BV (fictional)", trade="plumbing", framework=True)
    c("SUP-002", "supplier", "Voltwerk Elektra (fictional)", trade="electrical", framework=True)
    c("SUP-003", "supplier", "QuickLock Sloten (fictional)", trade="locksmith", framework=False)
    c("POL-001", "policy", "Emergency repair authorisation", rule="Property manager may authorise up to the limit; above it the regional director approves first.",
      threshold_eur=5000, effective_from="2026-09-01", lifecycle="approved")
    c("APR-001", "approval", "Property manager approval (up to limit)", limit_eur=5000, condition="Emergency repair at or below the limit")
    c("APR-002", "approval", "Regional director approval (above limit)", condition="Emergency repair above the limit, before work starts")
    for sid, t, dl in [("EVR-001", "Ticket number of the maintenance request", ""), ("EVR-002", "Photos before work starts", ""),
                       ("EVR-003", "Written quote or emergency call-out form", ""), ("EVR-004", "Supplier completion report", "48 hours"),
                       ("EVR-005", "Second quote (above €2,500, non-framework supplier)", "5 working days")]:
        c(sid, "evidence_req", t, kind=t, deadline=dl)
    b.link("ROLE-005", "owns", "POL-001")
    b.link("POL-001", "governs", "APR-001")
    b.link("POL-001", "governs", "APR-002")
    b.link("APR-001", "requires_approval_from", "ROLE-001")
    b.link("APR-002", "requires_approval_from", "ROLE-002")
    for e in ("EVR-001", "EVR-002", "EVR-003", "EVR-004", "EVR-005"):
        b.link("POL-001", "requires_evidence", e)
    c("WO-001", "work_order", "WO-2026-1187 Burst pipe, Kade Tower 4B", ticket="WO-2026-1187", priority="emergency",
      reported_at="2026-11-03T07:40", missing=["amount_eur", "photos", "approver"])
    b.link("WO-001", "located_in", "BLD-001")
    b.link("WO-001", "supplied_by", "SUP-001")
    b.link("WO-001", "requires_approval_from", "ROLE-001", confidence="inferred",
           rationale="Inferred from the call transcript; the amount is not known yet.")

    # ---------------- sources
    common = dict(audience=["all staff"], verification="verified")
    b.src("SRC-001", "Emergency repair authorisation procedure (v3)", _p(V3), source_system="drive",
          external_id="DPS-OPS-017", external_revision="v3", doc_type="procedure", owner="Head of Operations",
          steward="Facilities coordinator", language="en", sensitivity="internal", effective_from="2026-09-01",
          review_date="2027-09-01", authority="unknown", lifecycle="approved",
          locator="drive://dps/policies/emergency-repair-procedure-v3.docx", **common)
    b.src("SRC-002", "Procedure spoedreparaties (v2, 2024) — PDF", _p(V2_NL, "nl"), source_system="pdf",
          external_id="DPS-OPS-017", external_revision="v2", doc_type="procedure", owner="Hoofd Operations",
          steward="Facilities coordinator", language="nl", sensitivity="internal", effective_from="2024-03-01",
          review_date="2025-03-01", authority="unknown", lifecycle="approved",
          locator="drive://dps/archive/DPS-OPS-017-v2.pdf", **common)
    b.src("SRC-003", "#kade-tower-ops chat, 12 Oct 2026", _p([("Message", "Ops lead: for Kade Tower you can just sign off "
          "emergency jobs up to €7,500, Finance agreed that last year. No need for a second quote with FixIt.")]),
          source_system="slack", external_id="C0KADE/1760263200.000100", external_revision="1", doc_type="chat message",
          owner="", steward="", language="en", audience=["Operations"], sensitivity="internal",
          effective_from="2026-10-12", authority="informal", lifecycle="reviewed", verification="unverified",
          locator="slack://dps/C0KADE/p1760263200000100")
    b.src("SRC-004", "Call transcript: burst pipe, Kade Tower 4B", _p([
        ("00:00–00:40", "Tenant: There's water coming through my ceiling, it's bulging. Support agent: I'm logging that now as "
         "ticket WO-2026-1187 and sending a plumber."),
        ("00:40–01:20", "Support agent: The property manager can approve the plumber straight away because it's an emergency. "
         "Tenant: Do I need to pay anything? Support agent: No, Delta pays the supplier directly."),
        ("01:20–01:50", "Huurder: Moet ik foto's maken? Support agent: Ja graag, foto's van de schade helpen ons.")]),
        restricted=True, source_system="gong", external_id="call-88213", external_revision="1", doc_type="call transcript",
        owner="Head of Customer Support", steward="Support team lead", language="mixed", audience=["Customer Support"],
        sensitivity="restricted", effective_from="2026-11-03", review_date="2027-05-03", authority="reference",
        lifecycle="approved", verification="unverified", locator="gong://dps/calls/88213")
    b.src("SRC-005", "Copy of Emergency repair authorisation procedure (v3)", _p(V3), source_system="drive",
          external_id="drive-file-7731", external_revision="1", doc_type="procedure", owner="", steward="", language="en",
          audience=["Operations"], sensitivity="internal", effective_from="2026-09-01", authority="unknown", lifecycle="approved",
          verification="unverified", locator="drive://dps/shared/ops-team/Copy of emergency-repair-procedure-v3.docx")
    b.src("SRC-006", "Ticket WO-2026-1187 (incomplete)", _p([("Ticket", "Burst pipe, Kade Tower flat 4B. Supplier: FixIt "
          "Loodgieters. Estimated cost: not entered. Photos: none attached. Approved by: not entered.")]),
          source_system="ticketing", external_id="WO-2026-1187", external_revision="3", doc_type="ticket record",
          owner="Property manager", steward="", language="en", audience=["Operations", "Customer Support"],
          sensitivity="internal", effective_from="2026-11-03", authority="reference", lifecycle="approved",
          verification="unverified", locator="ticketing://dps/WO-2026-1187")
    b.src("SRC-007", "Procurement appendix B: framework supplier rates", _p([
        ("Plumbing", "FixIt Loodgieters BV: emergency call-out €145 per hour, minimum two hours; materials at cost plus 8%."),
        ("Electrical", "Voltwerk Elektra: emergency call-out €160 per hour, minimum one hour.")]),
        restricted=True, source_system="drive", external_id="DPS-FIN-004-B", external_revision="2026-1", doc_type="policy",
        owner="Finance controller", steward="Procurement officer", language="en", audience=["Finance", "Operations", "Legal"],
        sensitivity="restricted", effective_from="2026-01-01", review_date="2026-12-31", authority="authoritative",
        lifecycle="approved", verification="verified", locator="drive://dps/finance/procurement/appendix-b-2026.pdf")
    b.src("SRC-008", "Tenant FAQ: urgent repairs", _p([
        ("What counts as an emergency?", "A burst pipe, a gas smell, no heating in winter, or a power failure. Call the 24/7 line."),
        ("Do I pay the supplier?", "No. Delta Property Services pays the supplier directly for approved repairs.")]),
        source_system="notion", external_id="notion-page-faq-repairs", external_revision="12", doc_type="FAQ",
        owner="", steward="Support team lead", language="en", audience=["tenants", "Customer Support"], sensitivity="public",
        effective_from="2026-06-01", review_date="2027-06-01", authority="reference", lifecycle="approved",
        verification="verified", locator="notion://dps/tenant-faq/urgent-repairs")
    for sid, con in [("SRC-001", "CON-010"), ("SRC-002", "CON-010"), ("SRC-003", "CON-013"), ("SRC-004", "CON-014"),
                     ("SRC-005", "CON-010"), ("SRC-006", "CON-015"), ("SRC-007", "CON-011"), ("SRC-008", "CON-012")]:
        b.link(sid, "classified_as", con)
    b.link("ROLE-006", "stewards", "SRC-001")
    b.link("ROLE-003", "owns", "SRC-007")
    b.link("POL-001", "cites", "SRC-001")

    # ---------------- claims (extracted from exact passages)
    def claim(sid, title, src, ordinal, key, value, unit="", kind="claim", verification="verified", applies_to="",
              visibility="project"):
        o = b.obj(sid, "claim", title, visibility=visibility, claim_key=key, value=str(value), unit=unit, kind=kind,
                  passage_ordinal=ordinal, source_revision=1, verification=verification, applies_to=applies_to)
        b.link(sid, "extracted_from", src)
        return o
    claim("CLM-001", "A property manager may authorise an emergency repair up to €5,000 including VAT.", "SRC-001", 2,
          "emergency_repair.pm_limit_eur", 5000, "EUR", applies_to="property manager")
    claim("CLM-002", "De property manager mag een spoedreparatie goedkeuren tot € 2.500 inclusief btw.", "SRC-002", 2,
          "emergency_repair.pm_limit_eur", 2500, "EUR", applies_to="property manager")
    claim("CLM-003", "For Kade Tower a property manager can sign off emergency jobs up to €7,500.", "SRC-003", 1,
          "emergency_repair.pm_limit_eur", 7500, "EUR", verification="unverified", applies_to="property manager (Kade Tower)")
    claim("CLM-004", "Evidence required: ticket number, photos before work, a written quote or emergency call-out form, and a "
          "supplier completion report within 48 hours.", "SRC-001", 3, "emergency_repair.required_evidence",
          "ticket number; photos before work; quote or call-out form; completion report within 48 hours")
    claim("CLM-005", "Bewijs: meldingsnummer en foto's; offerte niet verplicht bij spoed.", "SRC-002", 3,
          "emergency_repair.required_evidence", "meldingsnummer; foto's")
    claim("CLM-006", "A second quote is needed within five working days, unless a framework supplier did the work.", "SRC-001", 3,
          "emergency_repair.second_quote_above_eur", 2500, "EUR")
    claim("CLM-007", "The property manager can approve the plumber straight away because it is an emergency.", "SRC-004", 2,
          "emergency_repair.immediate_approval", "yes", kind="interpretation", verification="unverified", visibility="restricted")
    claim("CLM-008", "FixIt Loodgieters emergency call-out: €145 per hour, minimum two hours.", "SRC-007", 1,
          "supplier.fixit.callout_rate_eur_h", 145, "EUR/h", visibility="restricted")
    claim("CLM-009", "Delta pays the supplier directly for approved repairs; tenants do not pay.", "SRC-008", 2,
          "tenant.pays_supplier", "no")
    claim("CLM-010", "An emergency repair is work that must start within 24 hours to prevent danger, serious damage or loss of an "
          "essential service.", "SRC-001", 1, "emergency_repair.definition", "start within 24 hours")

    # ---------------- access: restricted sources and their grants
    for h in ("dps-support", "svc-support-agent", "dps-ops"):
        b.grant("SRC-004", h, "Handle the tenant's request")
        b.grant("CLM-007", h, "Inherited from SRC-004")
    for h in ("dps-finance", "dps-legal", "dps-ops"):
        b.grant("SRC-007", h, "Approve and audit supplier costs")
        b.grant("CLM-008", h, "Inherited from SRC-007")

    # ---------------- cases to classify (exercise 02)
    for sid, t, lang in [("CASE-001", "Water is leaking through the ceiling of flat 4B and the ceiling is bulging.", "en"),
                         ("CASE-002", "One of the two lifts in Havenpoort Offices is out of service since this morning.", "en"),
                         ("CASE-003", "Someone tried to force the main entrance of De Linde overnight; the lock is damaged.", "en"),
                         ("CASE-004", "Melding: de kraan in de keuken lekt een beetje.", "nl")]:
        b.obj(sid, "case_item", t[:80], text=t, lang=lang)

    # ---------------- discovery material (exercise 01)
    dept_tree = {"tree": [{"label": "Intranet", "children": [
        {"label": "Operations", "children": [{"label": "Policies", "children": [{"label": "Archive", "target": "SRC-002"}]},
                                             {"label": "Shared drive", "target": "SRC-005"}]},
        {"label": "Finance", "children": [{"label": "Procurement", "target": "SRC-007"}]},
        {"label": "Customer Support", "children": [{"label": "Tenant FAQ", "target": "SRC-008"},
                                                   {"label": "Call library", "target": "SRC-004"}]},
        {"label": "Facilities", "children": [{"label": "Procedures", "target": "SRC-001"}]}]}]}
    b.obj("ART-001", "artefact", "Original intranet structure (departmental)", template="nav_tree", structured=dept_tree,
          lifecycle="approved", learning_record=False)
    b.obj("ART-002", "artefact", "Interview brief: Head of Operations (fictional)", template="other", lifecycle="approved",
          learning_record=False, body=(
              "## Who\nHead of Operations (fictional role holder). 25-minute interview.\n\n"
              "## What they said\n- \"Property managers ask me every week whether they can approve a repair.\"\n"
              "- \"Half the team still opens the old PDF from the archive folder.\"\n"
              "- \"Support tells tenants things on the phone that are not in any procedure.\"\n"
              "- \"Finance keeps the supplier rates; nobody else should see them.\"\n"
              "- \"I want one place, one owner, and a review date on everything.\"\n\n"
              "## Recurring questions\n- What is my approval limit?\n- What evidence do I need?\n- Who do I call out of hours?\n"
              "- Can a tenant be charged?\n\n## Audiences\nProperty managers, regional directors, support agents, finance, tenants."))

    _layout(conn, ramon, p, b.ids)
    from .delta_key import load_key
    load_key(conn, p["id"])
    from . import ingest
    ingest.ensure_connectors(conn, p["id"])
    core.audit(conn, ramon, ws["id"], p["id"], "create", "project", p["id"], "Seeded Delta Property Services case (synthetic)")
    return ws


def _layout(conn, actor, p, ids):
    groups = [("CON-", 0), ("SRC-", 1), ("CLM-", 2), ("ROLE-", 3), ("POL-", 4), ("APR-", 4), ("EVR-", 4), ("BLD-", 5),
              ("SUP-", 5), ("WO-", 5), ("CASE-", 6)]
    col_rows = {}
    pos = []
    for sid in sorted(ids):
        col = next((c for pre, c in groups if sid.startswith(pre)), 7)
        r = col_rows.get(col, 0)
        col_rows[col] = r + 1
        pos.append({"object_id": ids[sid], "x": col * 300.0, "y": r * 110.0, "pinned": True})
    core.save_positions(conn, actor, p["id"], "map", pos)


def reset(conn: Connection, actor: dict) -> dict:
    """Remove and rebuild only the Delta demonstration workspace."""
    ws = row(conn, "select * from workspace where slug=:s", s=SLUG)
    if ws:
        if core.role_in(conn, actor, ws["id"]) != "owner":
            raise ApiError(403, "owner_only", "Only the owner of the demonstration workspace can reset it.")
        purge(conn, ws["id"])
    seed(conn, actor)
    ws = row(conn, "select * from workspace where slug=:s", s=SLUG)
    ps = {r["key"]: str(r["id"]) for r in rows(conn, "select id, key from project where workspace_id=:w", w=ws["id"])}
    return {"reset": SLUG, "project_id": ps[PROJECT_KEY], "projects": ps}


def purge(conn: Connection, workspace_id) -> None:
    execute(conn, "set local explorer.allow_purge = 'on'")
    pids = [r["id"] for r in rows(conn, "select id from project where workspace_id=:w", w=workspace_id)]
    if pids:
        execute(conn, "delete from lab_key.eval_question where project_id = any(:p)", p=pids)
    execute(conn, "delete from evidence where workspace_id=:w", w=workspace_id)
    execute(conn, "delete from baseline_link where baseline_id in (select id from baseline where workspace_id=:w)", w=workspace_id)
    execute(conn, "delete from baseline_object where baseline_id in (select id from baseline where workspace_id=:w)", w=workspace_id)
    execute(conn, "update baseline set supersedes_id=null where workspace_id=:w", w=workspace_id)
    execute(conn, "delete from baseline where workspace_id=:w", w=workspace_id)
    execute(conn, "delete from workspace where id=:w", w=workspace_id)
