"""Guided practice: exercises, attempts, checks, hints, reviews and critique.

An exercise opens real project objects, describes an imperfect situation, explains the concept, asks for a
change, runs checks the learner can rerun, and asks for a rationale. Attempts are learning records: they are
stored apart from approvals and can never approve a policy, source or baseline.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import jsonb, row, rows, scalar
from . import templates as T
from . import vocab

COMPETENCIES = [
    {"key": "ia", "label": "Information architecture at scale", "core": True},
    {"key": "knowledge", "label": "Practical knowledge systems", "core": True},
    {"key": "saas", "label": "SaaS platform operation", "core": True},
    {"key": "enablement", "label": "Non-technical stakeholder enablement", "core": True},
    {"key": "governance", "label": "Governance collaboration", "core": True},
    {"key": "communication", "label": "Communication", "core": True},
    {"key": "context_platform", "label": "Context platform evaluation (Qontext.ai or comparable)", "core": False},
    {"key": "mcp", "label": "MCP", "core": False},
    {"key": "metadata_governance", "label": "Metadata and knowledge governance", "core": False},
]
COMPETENCY_NOTE = ("Competency areas are taken from a public vacancy (n8n, Internal Context Engineer) as a reference "
                   "only. The employer does not mandate this stack or endorse this curriculum.")


@dataclass
class Exercise:
    key: str
    module: str
    title: str
    competencies: list[str]
    goal: str
    concept: str
    example: str
    situation: str
    task: list[str]
    hints: list[str]
    focus: list[str]
    view: str
    checks: Callable
    rubric: list[str] = field(default_factory=list)
    artefacts: list[str] = field(default_factory=list)
    min_rationale: int = 80
    scenario: str = "primary"


# ---------------------------------------------------------------- helpers used by checks

def obj(conn, pid, sid):
    return row(conn, f"select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.stable_id=:s", p=pid, s=sid)


def live_link(conn, pid, s, t, d) -> dict | None:
    return row(conn, """select l.* from design_link l join design_object a on a.id=l.source_id join design_object b on b.id=l.target_id
                        where l.project_id=:p and a.stable_id=:s and b.stable_id=:d and l.type_key=:t and l.retired_at is null""",
               p=pid, s=s, d=d, t=t)


def artefacts(conn, pid, template):
    return rows(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.type_key='artefact'
                          and o.retired_at is null and o.attributes->>'template'=:t order by o.updated_at desc""", p=pid, t=template)


def known_sources(conn, pid) -> set[str]:
    return {r["stable_id"] for r in rows(conn, "select stable_id from design_object where project_id=:p and type_key='source'", p=pid)}


def chk(id_, label, passed, detail=""):
    return {"id": id_, "label": label, "passed": bool(passed), "detail": detail}


def artefact_checks(conn, pid, template, label=None):
    arts = artefacts(conn, pid, template)
    if not arts:
        return [chk(f"{template}:exists", f"{label or T.LABELS[template]} exists", False,
                    f"Create a {T.LABELS[template].lower()} from the template.")]
    a = arts[0]
    res = T.validate(template, a["attributes"], known_sources(conn, pid))
    return [chk(f"{template}:exists", f"{label or T.LABELS[template]} exists ({a['stable_id']})", True)] + \
        [dict(c, id=f"{template}:{c['id']}", label=f"{a['stable_id']}: {c['label']}") for c in res]


def lab_events(conn, pid, kind):
    return rows(conn, "select * from lab_event where project_id=:p and kind=:k order by created_at desc", p=pid, k=kind)


# ---------------------------------------------------------------- checks per exercise

def checks_first(conn, actor, p, attempt):
    from . import retrieval
    pid = p["id"]
    out = []
    c1 = obj(conn, pid, "CON-001")
    labs = [l["label"].lower() for l in vocab.labels_of(c1)] if c1 else []
    out.append(chk("synonym", "“spoedreparatie” is a Dutch label of CON-001 Emergency repair", "spoedreparatie" in labs,
                   "Add it on CON-001 in Vocabulary." if "spoedreparatie" not in labs else ""))
    s1, s2 = obj(conn, pid, "SRC-001"), obj(conn, pid, "SRC-002")
    out.append(chk("authority", "SRC-001 is marked authoritative", s1 and s1["attributes"].get("authority") == "authoritative"))
    a2 = s2["attributes"] if s2 else {}
    out.append(chk("superseded", "SRC-002 is superseded with an end date before v3 took effect",
                   a2.get("lifecycle") == "superseded" and a2.get("effective_to") and a2["effective_to"] < (s1["attributes"].get("effective_from") or "9999"),
                   f"lifecycle {a2.get('lifecycle')}, effective to {a2.get('effective_to') or '—'}"))
    out.append(chk("supersedes_link", "SRC-001 supersedes SRC-002 (link)", live_link(conn, pid, "SRC-001", "supersedes", "SRC-002")))
    r = retrieval.retrieve(conn, actor, pid, "spoedreparatie", "dps-ops")
    cited = {c["source"] for c in r["answer"]["citations"]}
    out.append(chk("rerun", "Rerun as Operations: “spoedreparatie” answers from SRC-001 and not from SRC-002",
                   r["answer"]["status"] == "answered" and "SRC-001" in cited and "SRC-002" not in cited,
                   f"status {r['answer']['status']}, cites {', '.join(sorted(cited)) or 'nothing'}"))
    cmps = retrieval.list_comparisons(conn, actor, pid)
    good = [c for c in cmps if "SRC-002" in c["before"]["sources"] and "SRC-001" in c["after"]["sources"]
            and "SRC-002" not in c["after"]["sources"]]
    out.append(chk("comparison", "A saved before/after comparison shows the wrong and the corrected result", good,
                   f"{len(cmps)} comparison(s) saved."))
    return out


def checks_ia(conn, actor, p, attempt):
    pid = p["id"]
    out = artefact_checks(conn, pid, "discovery")
    arts = artefacts(conn, pid, "discovery")
    if arts:
        body = arts[0]["attributes"].get("body", "")
        refs = set(T.SRC_REF.findall(T.sections(body).get("Sources inventory", "")))
        out.append(chk("inventory", "Sources inventory lists at least six sources by ID", len(refs) >= 6, f"{len(refs)} listed."))
    out += artefact_checks(conn, pid, "nav_tree")
    tests = lab_events(conn, pid, "tree_test")
    task = [t for t in tests if t["payload"].get("tree") == "task"]
    dept = [t for t in tests if t["payload"].get("tree") == "department"]
    out.append(chk("tree_test", "Tree test with three goals run on your task-based tree", task and len(task[0]["payload"].get("goals", [])) >= 3))
    out.append(chk("baseline", "Same tree test run on the original departmental structure", bool(dept)))
    return out


def checks_taxonomy(conn, actor, p, attempt):
    pid = p["id"]
    v = vocab.vocabulary(conn, actor, pid)
    iss = v["issues"]
    out = [chk("cycles", "No cycles in the hierarchy", not iss["cycles"], "; ".join(" → ".join(c) for c in iss["cycles"])),
           chk("ambiguous", "No label means two concepts in one facet", not iss["ambiguous_labels"],
               "; ".join(f"“{a['label']}” on {', '.join(a['concepts'])}" for a in iss["ambiguous_labels"])),
           chk("orphans", "No orphaned concepts", not iss["orphans"], ", ".join(iss["orphans"]))]
    try:
        r = vocab.resolve(conn, actor, pid, "CON-008")
        out.append(chk("merge", "CON-008 Urgent repair is merged and redirects to CON-001", r["resolved"] == "CON-001",
                       " → ".join(r["hops"])))
    except ApiError as e:
        out.append(chk("merge", "CON-008 Urgent repair is merged and redirects to CON-001", False, e.message))
    from .delta_key import QUESTIONS  # noqa: F401  (key lives outside retrieval)
    expect = {"CASE-001": "CON-001", "CASE-003": "CON-006", "CASE-004": "CON-005"}
    for case in ("CASE-001", "CASE-002", "CASE-003", "CASE-004"):
        targets = [r["stable_id"] for r in rows(conn, """select d.stable_id from design_link l join design_object s on s.id=l.source_id
                    join design_object d on d.id=l.target_id where l.project_id=:p and s.stable_id=:c and l.type_key='classified_as'
                    and l.retired_at is null""", p=pid, c=case)]
        ok = bool(targets) and (case not in expect or expect[case] in targets)
        out.append(chk(f"classify:{case}", f"{case} is classified" + ("" if case not in expect else " as the key expects"), ok,
                       ", ".join(targets) or "not classified"))
    return out


def checks_ontology(conn, actor, p, attempt):
    from . import ontology
    pid = p["id"]
    out = []
    inferred = row(conn, """select l.confidence from design_link l join design_object s on s.id=l.source_id join design_object d on d.id=l.target_id
                            where l.project_id=:p and s.stable_id='WO-001' and d.stable_id='ROLE-001'
                            and l.type_key='requires_approval_from' and l.retired_at is null""", p=pid)
    out.append(chk("inferred", "The inferred approval link on WO-001 is confirmed or removed", not inferred or inferred["confidence"] == "confirmed"))
    wo = obj(conn, pid, "WO-001")
    out.append(chk("amount", "WO-001 has an amount", wo and wo["attributes"].get("amount_eur") is not None))
    out.append(chk("governs", "POL-001 governs WO-001", live_link(conn, pid, "POL-001", "governs", "WO-001")))
    out.append(chk("invalid_edge", "You tried an invalid edge and saw it rejected", lab_events(conn, pid, "invalid_edge")))
    rep = ontology.validate_model(conn, actor, pid)
    out.append(chk("cardinality", "No cardinality violations in the ontology", not rep["violations"],
                   "; ".join(v["message"] for v in rep["violations"][:4])))
    ans = ontology.answer_work_order(conn, actor, pid, "WO-001")
    out.append(chk("traverse", "The map answers who approves WO-001 and what evidence it needs",
                   ans["approver"] and len(ans["evidence"]) >= 4, ans["summary"]))
    return out


def checks_metadata(conn, actor, p, attempt):
    from . import quality
    pid = p["id"]
    out = artefact_checks(conn, pid, "data_dictionary")
    arts = artefacts(conn, pid, "data_dictionary")
    if arts:
        fields = {str(r.get("field", "")).strip().lower().replace(" ", "_") for r in (arts[0]["attributes"].get("structured") or {}).get("rows", [])}
        from .sources import REQUIRED_META
        missing = [f for f in REQUIRED_META if f not in fields]
        out.append(chk("dictionary_fields", "Dictionary defines every required metadata field", not missing, ", ".join(missing)))
    out += artefact_checks(conn, pid, "metadata_template")
    q = quality.queue(conn, actor, pid)
    m = {x["key"]: x for x in q["measures"]}
    out.append(chk("missing_fields", "Approved sources have all required metadata", m["missing_metadata"]["numerator"] == 0,
                   ", ".join(r["stable_id"] for r in m["missing_metadata"]["records"])))
    out.append(chk("date_conflicts", "No conflicting effective dates for the same rule", m["conflicting_claims"]["numerator"] == 0,
                   ", ".join(r["stable_id"] for r in m["conflicting_claims"]["records"])))
    out.append(chk("unverified", "Claims on approved sources are verified or disputed", m["unverified_claims"]["numerator"] == 0,
                   ", ".join(r["stable_id"] for r in m["unverified_claims"]["records"])))
    out.append(chk("trace", "You traced a claim to its passage", lab_events(conn, pid, "trace")))
    return out


def checks_contribution(conn, actor, p, attempt):
    pid = p["id"]
    out = artefact_checks(conn, pid, "style_guide") + artefact_checks(conn, pid, "procedure")
    arts = artefacts(conn, pid, "procedure")
    if arts:
        out.append(chk("from_transcript", "The procedure cites the call transcript it was written from (SRC-004)",
                       "SRC-004" in (arts[0]["attributes"].get("body") or "")))
    out += artefact_checks(conn, pid, "announcement")
    out.append(chk("review", "Editorial review is recorded on this attempt", attempt and attempt.get("review")))
    return out


def checks_ingest(conn, actor, p, attempt):
    pid = p["id"]
    runs = rows(conn, """select c.kind, r.mode, r.stats, r.log from ingest_run r join ingest_connector c on c.id=r.connector_id
                         where c.project_id=:p order by r.started_at""", p=pid)
    kinds = {r["kind"] for r in runs if r["mode"] == "sync" and r["kind"] != "webhook"}
    out = [chk("all_connectors", "Synced all four fixture connectors", {"slack", "gong", "drive", "notion"} <= kinds,
               ", ".join(sorted(kinds)))]
    out.append(chk("preview", "Previewed before syncing", any(r["mode"] == "preview" for r in runs)))
    out.append(chk("replay", "A replay imported nothing new (idempotent)",
                   any(r["mode"] == "replay" and r["stats"].get("imported", 0) == 0 and r["stats"].get("seen", 0) > 0 for r in runs)))
    out.append(chk("retry", "Saw bounded retry on an injected rate limit", any(r["stats"].get("retried", 0) > 0 for r in runs)))
    out.append(chk("revoked", "Diagnosed a revoked credential",
                   any(any(l.get("code") == "invalid_auth" for l in (r["log"] or [])) for r in runs)))
    bad = rows(conn, """select c.label, i.external_id, i.error_code from ingest_item i join ingest_connector c on c.id=i.connector_id
                        where c.project_id=:p and i.status='failed'""", p=pid)
    esc = artefacts(conn, pid, "vendor_escalation")
    esc_text = " ".join(a["attributes"].get("body", "") for a in esc)
    unhandled = [b for b in bad if b["external_id"] not in esc_text]
    out.append(chk("failed_queue", "Every failed item is recovered, skipped with a reason, or escalated", not unhandled,
                   ", ".join(f"{b['external_id']} ({b['error_code']})" for b in unhandled)))
    if esc:
        out += artefact_checks(conn, pid, "vendor_escalation")
    return out


def checks_governance(conn, actor, p, attempt):
    from . import governance
    pid = p["id"]
    out = artefact_checks(conn, pid, "access_matrix")
    rev = governance.access_review(conn, actor, pid)
    out.append(chk("coverage", "The matrix covers every person and service identity in the workspace", not rev["missing_principals"],
                   ", ".join(rev["missing_principals"])))
    out.append(chk("least_privilege", "Least-privilege review: actual grants match the matrix", not rev["discrepancies"],
                   "; ".join(d["message"] for d in rev["discrepancies"][:4])))
    out += artefact_checks(conn, pid, "decision_record")
    out.append(chk("revocation", "You revoked at least one grant", scalar(conn, """select count(*) from object_grant g join design_object o
               on o.id=g.object_id where o.project_id=:p and g.revoked_at is not null""", p=pid)))
    probe = governance.latest_probe(conn, pid)
    out.append(chk("probe", "Server-side permission probe ran with zero leaks", probe and probe["leaks"] == 0,
                   f"{probe['checked']} checks, {probe['leaks']} leaks" if probe else "Run the probe in Governance."))
    return out


def checks_quality(conn, actor, p, attempt):
    from . import quality, retrieval, sources
    pid = p["id"]
    q = quality.queue(conn, actor, pid)
    m = {x["key"]: x for x in q["measures"]}
    out = [chk("owners", "No source without an owner", m["missing_owner"]["numerator"] == 0,
               ", ".join(r["stable_id"] for r in m["missing_owner"]["records"]))]
    c3 = obj(conn, pid, "CLM-003")
    out.append(chk("disagreement", "The Kade Tower exception claim (CLM-003) is marked disputed",
                   c3 and c3["attributes"].get("verification") == "disputed"))
    out += artefact_checks(conn, pid, "decision_record", "Decision record for the disagreement")
    s1 = obj(conn, pid, "SRC-001")
    rev = sources.passage_revision(conn, s1["id"]) if s1 else 0
    out.append(chk("new_revision", "SRC-001 has a new approved revision (policy change)", rev and rev >= 2 and
                   s1["attributes"].get("lifecycle") == "approved", f"text revision {rev}"))
    stale_claims = [r for r in rows(conn, """select o.stable_id, coalesce((o.attributes->>'source_revision')::int, 1) as rv,
                                 coalesce((o.attributes->>'passage_ordinal')::int, 1) as ord
                                 from design_object o join design_link l on l.source_id=o.id and l.type_key='extracted_from'
                                 join design_object s on s.id=l.target_id where s.stable_id='SRC-001' and o.project_id=:p
                                 and o.retired_at is null""", p=pid)
                    if s1 and r["rv"] < (rev or 0) and sources.text_changed(conn, s1["id"], r["rv"], rev, r["ord"])]
    out.append(chk("claims_rechecked", "Claims on SRC-001 point at its current revision", not stale_claims,
                   ", ".join(r["stable_id"] for r in stale_claims)))
    out.append(chk("claim_text", "Every claim says the same amount as its passage", m["claim_mismatch"]["numerator"] == 0,
                   "; ".join(f"{r['stable_id']}: {r['why']}" for r in m["claim_mismatch"]["records"])))
    ans = retrieval.answers(conn, actor, pid)
    out.append(chk("answers", "Saved answers exist and none still needs revalidation", ans and not [a for a in ans if a["status"] != "current"],
                   f"{len(ans)} saved, {len([a for a in ans if a['status'] != 'current'])} need revalidation"))
    return out


def checks_retrieval(conn, actor, p, attempt):
    from . import retrieval
    pid = p["id"]
    q = "Can a property manager authorise an emergency repair for €3,200, and what supporting evidence is required?"
    out = []
    for h in ("dps-support", "svc-support-agent"):
        r = retrieval.retrieve(conn, actor, pid, q, h)
        out.append(chk(f"answer:{h}", f"{h} gets an answer from SRC-001", r["answer"]["status"] == "answered" and
                       any(c["source"] == "SRC-001" for c in r["answer"]["citations"]), r["answer"]["status"]))
    agent = retrieval.retrieve(conn, actor, pid, "What is FixIt's emergency call-out rate?", "svc-support-agent")
    out.append(chk("restricted", "The service identity cannot retrieve procurement appendix B",
                   agent["answer"]["status"] == "abstained" and not any(x["source"] == "SRC-007" for x in agent["passages"])))
    ab = retrieval.retrieve(conn, actor, pid, "Can a tenant hire their own locksmith and claim the cost back?", "dps-support")
    out.append(chk("abstain", "Abstains when there is no evidence", ab["answer"]["status"] == "abstained"))
    side = rows(conn, """select distinct u.handle from retrieval_run r join app_user u on u.id=r.as_user_id where r.project_id=:p""", p=pid)
    hs = {s["handle"] for s in side}
    out.append(chk("side_by_side", "You compared a human role and a service identity side by side",
                   "svc-support-agent" in hs and len(hs) >= 2))
    out.append(chk("saved", "At least one answer is saved for reuse", scalar(conn, "select count(*) from answer_record where project_id=:p", p=pid)))
    return out


def checks_eval(conn, actor, p, attempt):
    pid = p["id"]
    runs = rows(conn, "select id, label, metrics, config, created_at from eval_run where project_id=:p order by created_at", p=pid)
    states = {r["config"].get("state") for r in runs}
    out = [chk("two_runs", "Two evaluation runs on different system states (before and after a change)", len(states) >= 2,
               f"{len(runs)} runs, {len(states)} states")]
    if runs:
        m = runs[-1]["metrics"]
        out.append(chk("no_disclosure", "Latest run: zero unauthorised disclosures", m.get("unauthorised_disclosures") == 0,
                       str(m.get("unauthorised_disclosures"))))
        out.append(chk("top3", "Latest run: correct source in top three for at least 80% of answerable questions",
                       (m.get("top3_rate") or 0) >= 0.8, f"{round((m.get('top3_rate') or 0) * 100)}%"))
        out.append(chk("abstention", "Latest run: correct abstention for at least 80% of no-answer questions",
                       (m.get("abstention_rate") or 0) >= 0.8, f"{round((m.get('abstention_rate') or 0) * 100)}%"))
    out.append(chk("human_review", "At least one result has a human semantic judgement",
                   any(any(x.get("human") for x in (r_["results"] or [])) for r_ in rows(conn, "select results from eval_run where project_id=:p", p=pid))))
    return out


def checks_enable(conn, actor, p, attempt):
    pid = p["id"]
    out = artefact_checks(conn, pid, "onboarding_kit")
    sess = rows(conn, "select * from onboarding_session where project_id=:p", p=pid)
    out.append(chk("session", "At least one onboarding session is recorded", sess,
                   ", ".join(f"{s['mode']}{' (consented)' if s['consent'] else ''}" for s in sess)))
    arts = artefacts(conn, pid, "onboarding_kit")
    out.append(chk("follow_up", "A follow-up maintenance review date is set on the kit",
                   arts and arts[0]["attributes"].get("review_date")))
    return out


def checks_transfer(conn, actor, p, attempt):
    from . import retrieval
    pid = p["id"]
    out = []
    c1 = obj(conn, pid, "CON-001")
    labs = [l["label"].lower() for l in vocab.labels_of(c1)] if c1 else []
    out.append(chk("synonym", "The colloquial Dutch word used by residents is a label of CON-001 Access fob", "druppel" in labs,
                   "" if "druppel" in labs else "Which word do the old PDF and the residents use?"))
    s1, s2 = obj(conn, pid, "SRC-001"), obj(conn, pid, "SRC-002")
    out.append(chk("authority", "The current procedure is marked authoritative", s1 and s1["attributes"].get("authority") == "authoritative"))
    a2 = s2["attributes"] if s2 else {}
    out.append(chk("superseded", "The 2023 procedure is superseded with an end date before the current one took effect",
                   a2.get("lifecycle") == "superseded" and a2.get("effective_to") and a2["effective_to"] < (s1["attributes"].get("effective_from") or "9999"),
                   f"lifecycle {a2.get('lifecycle')}, effective to {a2.get('effective_to') or '—'}"))
    out.append(chk("supersedes_link", "SRC-001 supersedes SRC-002 (link)", live_link(conn, pid, "SRC-001", "supersedes", "SRC-002")))
    r = retrieval.retrieve(conn, actor, pid, "Wat kost een nieuwe druppel?", "svc-support-agent")
    cited = {c["source"] for c in r["answer"]["citations"]}
    out.append(chk("rerun", "The support assistant answers “Wat kost een nieuwe druppel?” from SRC-001, not SRC-002",
                   r["answer"]["status"] == "answered" and "SRC-001" in cited and "SRC-002" not in cited,
                   f"status {r['answer']['status']}, cites {', '.join(sorted(cited)) or 'nothing'}"))
    reg = retrieval.retrieve(conn, actor, pid, "Which fob serial belongs to flat 4B in Kade Tower?", "svc-support-agent")
    out.append(chk("restricted", "The support assistant cannot retrieve the resident register",
                   reg["answer"]["status"] == "abstained" and not any(x["source"] == "SRC-004" for x in reg["passages"])))
    runs = rows(conn, "select metrics, config from eval_run where project_id=:p order by created_at", p=pid)
    states = {x["config"].get("state") for x in runs}
    out.append(chk("eval_before_after", "Two evaluation runs on different states (before and after your change)", len(states) >= 2,
                   f"{len(runs)} runs, {len(states)} states"))
    if runs:
        m = runs[-1]["metrics"]
        out.append(chk("eval_all", "Latest evaluation: every held-out question passes, with zero disclosures",
                       m.get("passed") == m.get("questions") and m.get("unauthorised_disclosures") == 0,
                       f"{m.get('passed')}/{m.get('questions')} passed, {m.get('unauthorised_disclosures')} disclosures"))
    out.append(chk("no_hints", "Done without hints", not attempt["hints_used"], "Transfer has no hints by design."))
    return out


def checks_platform(conn, actor, p, attempt):
    from . import mcp
    pid = p["id"]
    out = artefact_checks(conn, pid, "fit_gap") + artefact_checks(conn, pid, "vendor_memo")
    probe = mcp.latest_parity(conn, pid)
    out.append(chk("mcp_parity", "MCP parity test passed (search, revision, relations, invalid IDs, revocation)",
                   probe and probe["passed"], f"{probe['ok']}/{probe['total']} checks" if probe else "Run the MCP parity test."))
    return out


EXERCISES: list[Exercise] = [
    Exercise("first-session", "A", "Find the authoritative emergency-repair rule", ["knowledge", "metadata_governance", "ia"],
             "Make a Dutch question return the current rule instead of an outdated one, and prove it with a before/after comparison.",
             "Retrieval only finds what the vocabulary connects. A synonym that is not linked to its concept hides the "
             "current source. An old document that nobody marked as superseded still looks valid. Authority is metadata "
             "you maintain, not something the search engine can guess.",
             "In a hospital, staff search for 'MRSA protocol' but the current document is titled 'Multi-resistant "
             "organism isolation'. Linking the synonym and retiring the 2019 PDF makes the 2024 protocol the only answer.",
             "Operations searches for “spoedreparatie” and gets a €2,500 limit. The current procedure says €5,000.",
             ["Retrieval: ask “spoedreparatie” as the Operations persona and save the run. Read the ranking rationale.",
              "Sources: compare SRC-001 and SRC-002. Find which one is current and why the old one still appears.",
              "Vocabulary: add “spoedreparatie” as a Dutch synonym of CON-001 Emergency repair.",
              "Sources: mark SRC-001 authoritative; mark SRC-002 superseded with an end date; link SRC-001 supersedes SRC-002.",
              "Retrieval: rerun the same question, save it, and save the comparison with a note.",
              "Write your rationale: what did you trade off, and what would you check next?"],
             ["Look at SRC-001 §5 (Document history): it names the document it replaces.",
              "The answer abstains after adding the synonym. That is progress: two in-force sources now disagree.",
              "Superseded sources still answer questions about the past if you give them an end date."],
             ["CON-001", "SRC-001", "SRC-002", "SRC-005"], "retrieval", checks_first,
             ["States why SRC-001 is authoritative with evidence", "Explains why abstaining was better than answering",
              "Names a remaining risk (e.g. the duplicate copy, the chat exception)"]),
    Exercise("01-discovery", "01", "Interview, inventory and task-based navigation", ["ia", "communication"],
             "Turn an interview into a source inventory and a task-based navigation, then test it against the old menu.",
             "People look for answers by task (\"approve a repair\"), not by department. A tree test measures whether they "
             "can find things before you build anything.",
             "A university library replaced faculty-based menus with tasks like 'borrow', 'cite', 'get help' and cut "
             "wrong turns in a tree test from 4 to 1 per task.",
             "The intranet is organised by department. Support staff cannot find the repair procedure.",
             ["Read the interview brief (ART-002) and the original structure (ART-001).",
              "Create Discovery notes: inventory at least six sources by ID, audiences, recurring questions, needs, pain points.",
              "Create a task-based Navigation tree with targets on its leaves.",
              "Run the tree test on your tree and on the original departmental tree, and compare."],
             ["Recurring questions are in the brief: approval limits, evidence, who to call.",
              "Give each leaf a target ID such as SRC-001."],
             ["ART-001", "ART-002"], "practice", checks_ia, ["Inventory is complete and specific", "Navigation reflects tasks"],
             ["discovery", "nav_tree"]),
    Exercise("02-taxonomy", "02", "Clean the controlled vocabulary", ["ia", "metadata_governance"],
             "Remove a hierarchy cycle, an ambiguous synonym and an orphan; merge a duplicate concept; classify four cases.",
             "A vocabulary has one preferred label per language, synonyms, a definition, examples and exclusions. Broader/"
             "narrower must not loop. One label should not mean two things in one facet.",
             "A retailer's 'jacket' sat under both 'outerwear' and 'suits'; merging and redirecting kept old links working.",
             "The hierarchy loops, “melding” means two things, and “Urgent repair” duplicates “Emergency repair”.",
             ["Vocabulary: fix the cycle between CON-002 and CON-004.",
              "Resolve “melding” (move it, qualify it, or keep it on one concept with a scope note).",
              "Give CON-040 Call-out charge a place (broader concept or top concept).",
              "Preview and merge CON-008 into CON-001; check the redirect.",
              "Classify CASE-001…CASE-004 with 'is a' links."],
             ["The cycle came from an old menu: which direction is true?", "Exclusions help with CASE-002."],
             ["CON-002", "CON-004", "CON-005", "CON-006", "CON-008", "CASE-001"], "vocabulary", checks_taxonomy,
             ["Definitions are clear and exclusive", "Classification decisions are justified"]),
    Exercise("03-ontology", "03", "Model relationships, not just categories", ["knowledge", "ia"],
             "Distinguish 'is a', 'part of', 'owns' and 'requires approval from'; confirm an inference; answer a question by traversal.",
             "Classification says what something is. Relationships say how real things connect. Endpoints, inverse labels "
             "and cardinality keep the graph trustworthy.",
             "In aviation maintenance, 'part of' (engine part of aircraft) and 'requires sign-off from' (licensed engineer) "
             "are different edges with different rules.",
             "WO-001 has no amount and an unconfirmed approval link.",
             ["Map: try to link WO-001 'is located in' a supplier and read the rejection.",
              "Set WO-001's amount (e.g. 3200) and confirm or remove the inferred approval link.",
              "Link POL-001 governs WO-001.",
              "Ask: who approves WO-001 and what evidence is required?"],
             ["Each work order is located in exactly one building."], ["WO-001", "POL-001", "ROLE-001", "BLD-004"], "map",
             checks_ontology, ["Explains the difference between the four relation types"]),
    Exercise("04-metadata", "04", "Metadata, provenance and authority", ["metadata_governance", "knowledge"],
             "Define the metadata, fix missing and conflicting fields, and trace a claim to its passage and ingestion run.",
             "A source, a claim extracted from it, and someone's interpretation are three different things. Each needs "
             "provenance: where it came from, which revision, who owns it.",
             "A newsroom keeps the original quote, the reporter's paraphrase and the editor's headline separately.",
             "Some approved sources have no owner, a duplicate copy is in circulation, and claims are unverified.",
             ["Create a Data dictionary for the required metadata fields.", "Create a Metadata template.",
              "Fix missing owners and review dates; archive or mark the duplicate copy.",
              "Mark claims verified or disputed after reading the passage.", "Trace one claim to its passage."],
             ["SRC-005 has the same content hash as SRC-001."], ["SRC-005", "SRC-008", "CLM-003"], "sources", checks_metadata,
             ["Dictionary definitions are usable by non-specialists"], ["data_dictionary", "metadata_template"]),
    Exercise("05-contribution", "05", "Write a procedure people can follow", ["communication", "enablement"],
             "Turn a messy call transcript into an actionable procedure and a short staff announcement, under a style guide.",
             "Templates and a style guide make contributions consistent: title, summary, scope, dates, citations, terms.",
             "A city council turned call-centre notes into a one-page 'missed bin collection' procedure with numbered steps.",
             "The call transcript (SRC-004) shows support improvising an approval rule.",
             ["Write a Style guide.", "Write a Procedure from SRC-004 using the template; cite SRC-001 and SRC-004.",
              "Write a Staff announcement (≤ 200 words): what changed and where to ask.",
              "Submit and request editorial review."],
             ["Use vocabulary terms: emergency repair, maintenance request."], ["SRC-004", "SRC-001"], "practice",
             checks_contribution, ["Clear for a new starter", "No unresolved ambiguity"],
             ["style_guide", "procedure", "announcement", "policy", "decision_record", "faq", "incident_lesson"]),
    Exercise("06-ingestion", "06", "Operate ingestion and recover from failures", ["saas"],
             "Preview and sync four fixture connectors, see duplicates versus conflicting versions, diagnose injected faults.",
             "Connectors carry source, external ID, revision, timestamps, permissions and provenance. Replays must be "
             "idempotent. Failures go to a queue with a reason.",
             "A payroll integration replayed the same file twice; idempotency keys meant nobody was paid twice.",
             "The connectors have a revoked token, a rate limit, a malformed record and an unmapped permission.",
             ["Sources › Ingestion: preview, then sync each connector.", "Inject a rate limit and a revoked credential; diagnose.",
              "Replay a connector and confirm nothing new was imported.",
              "Recover failed items, skip them with a reason, or write a redacted vendor escalation."],
             ["A copy of SRC-001 is a duplicate; the Finance draft is a conflicting version."], [], "sources", checks_ingest,
             ["Escalation is specific and redacted"], ["vendor_escalation"]),
    Exercise("07-governance", "07", "Access matrix and least privilege", ["governance", "metadata_governance"],
             "Draft the access matrix, record a decision with IT, Security and Legal questions, revoke a grant, and prove there are no leaks.",
             "Permissions must hold everywhere: search, suggestions, graph neighbours, snippets, exports, cached answers, agents.",
             "A bank's chatbot answered from a restricted HR memo because the cache ignored permissions; the fix was per-request checks.",
             "The support agent identity can read the call transcript, which holds tenant personal data.",
             ["Create an Access matrix covering every person and service identity.",
              "Create a Decision record on whether the agent may read transcripts.",
              "Revoke the agent's grant on SRC-004 if your decision says so.", "Run the permission probe."],
             ["The probe tests seven surfaces for each identity."], ["SRC-004", "SRC-007"], "governance", checks_governance,
             ["Objections are recorded, not hidden"], ["access_matrix", "decision_record"]),
    Exercise("08-quality", "08", "Freshness, lifecycle and disagreement", ["knowledge", "governance"],
             "Work the quality queue, resolve the Kade Tower disagreement, publish a policy change and revalidate answers.",
             "Every measure shows numerator, denominator and the records behind it. A new approved revision makes dependent "
             "answers eligible for revalidation.",
             "A pharmacy formulary flags every leaflet citing a withdrawn drug when the formulary changes.",
             "A chat claims a €7,500 exception; the policy is about to change.",
             ["Governance › Quality: fix owners and expired guidance.", "Mark CLM-003 disputed and record the decision.",
              "Publish SRC-001 revision 2 (e.g. limit €3,000 from 2027-01-01) and update its claims.",
              "Revalidate saved answers."],
             ["Save an answer in Retrieval first so there is something to revalidate.",
              "A claim has wording and a value. Both have to follow the passage.",
              "SRC-005 was an exact copy. What is it after you change the original?"], ["SRC-001", "CLM-003"], "governance",
             checks_quality, ["Rationale for the disagreement is recorded"], ["decision_record"]),
    Exercise("09-retrieval", "09", "Retrieval for people and agents", ["knowledge", "mcp"],
             "Compare what a support employee and the support agent identity retrieve, with citations, dates and abstentions.",
             "Start deterministic: approved, permitted content only, with ranking rationale and uncertainty.",
             "A legal research tool shows the statute version in force on the date of the case, not today's.",
             "Two audiences ask the same question.",
             ["Retrieval: run the main question side by side as Support and as the agent.",
              "Ask the rate question as the agent and as Finance.", "Ask the locksmith question and check the abstention.",
              "Save the good answer."], [], [], "retrieval", checks_retrieval, ["Explains why each passage was returned"]),
    Exercise("10-evaluation", "10", "Evaluate before and after a change", ["knowledge", "saas"],
             "Run the held-out questions before and after a change and read the failures and regressions.",
             "Retrieval quality (right source in the top three, correct abstention, no disclosure) is separate from answer quality.",
             "A search team kept a fixed set of 50 queries and ran it on every ranking change.",
             "You need evidence that your fixes helped and did not break anything.",
             ["Retrieval › Evaluation: run the evaluation, make a change, run it again, compare.",
              "Mark at least one answer as semantically correct or not."], [], [], "retrieval", checks_eval,
             ["Failure analysis is specific"]),
    Exercise("11-enablement", "11", "Onboard a contributor", ["enablement", "communication"],
             "Prepare an onboarding kit and record a session (solo simulation or an observed, consented participant).",
             "Enablement is measured by what people can do with only the guide, not by attendance.",
             "A clinic trained ward champions with a 15-minute walkthrough and a practice correction.",
             "A non-technical colleague must find the policy, submit a correction and schedule a review.",
             ["Create an Onboarding kit.", "Record a session. Solo simulation is labelled as such.",
              "Set a follow-up review date."], ["Never invent participants or results."], [], "practice", checks_enable,
             ["The walkthrough uses plain language"], ["onboarding_kit"]),
    Exercise("12-platform", "12", "Evaluate a platform and the MCP interface", ["context_platform", "mcp"],
             "Assess a context platform's fit and test the read-only MCP interface for permission parity.",
             "Separate documented capabilities, tested behaviour and assumptions. The core lab must run without MCP or paid accounts.",
             "An IT team compared two wikis on export, permissions and audit, and wrote one memo on a missing audit log.",
             "You need to say whether a platform would hold up, and prove agents see no more than people.",
             ["Create a Fit-gap assessment with seven dimensions.", "Write a Vendor feedback memo from one gap.",
              "Run the MCP parity test."], [], [], "practice", checks_platform, ["Claims are labelled by evidence type"],
             ["fit_gap", "vendor_memo", "briefing"]),
    Exercise("transfer-fob", "T", "Transfer: fix the access-fob answers on your own", ["knowledge", "metadata_governance", "ia"],
             "Apply what you did for emergency repairs to a different process, without hints, and prove it with the held-out evaluation.",
             "Transfer is the test of a skill: same pattern, different words, different owner, different restricted source. "
             "Nothing here tells you which fields to change.",
             "Your own first session: a synonym, an outdated document, an informal exception and a restricted source.",
             "Residents call it a “druppel”. The support assistant quotes a €25 fee. Find out what is true and for whom.",
             ["Run the evaluation first and save it as your baseline.",
              "Find out why the answers are wrong, and fix the vocabulary and source metadata.",
              "Check what each role and the support assistant can and cannot retrieve.",
              "Run the evaluation again and compare it with your baseline.",
              "Write your rationale: what was the same as the first session, and what was different?"],
             [], ["CON-001", "SRC-001", "SRC-002", "SRC-003"], "retrieval", checks_transfer,
             ["Diagnoses the cause before changing anything", "Names what transferred and what did not",
              "Keeps the restricted register out of agent answers"], scenario="transfer"),
]
BY_KEY = {e.key: e for e in EXERCISES}


# ---------------------------------------------------------------- attempts

def public(e: Exercise) -> dict:
    return {"key": e.key, "module": e.module, "title": e.title, "competencies": e.competencies, "goal": e.goal,
            "concept": e.concept, "example": e.example, "situation": e.situation, "task": e.task,
            "hint_count": len(e.hints), "focus": e.focus, "view": e.view, "rubric": e.rubric, "artefacts": e.artefacts,
            "min_rationale": e.min_rationale, "scenario": e.scenario}


def is_lab_project(conn, p) -> bool:
    return bool(scalar(conn, "select 1 from workspace where id=:w and slug='example-delta'", w=p["workspace_id"]))


def scenario_of(p) -> str:
    return "transfer" if p.get("key") == "FOB" else "primary"


def list_exercises(conn: Connection, actor: dict, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    if not is_lab_project(conn, p):
        return {"exercises": [], "next": None, "note": "Guided practice runs on the Delta Property Services case."}
    att = {a["exercise_key"]: a for a in rows(conn, """select distinct on (exercise_key) * from exercise_attempt
                where project_id=:p and user_id=:u order by exercise_key, started_at desc""", p=p["id"], u=actor["id"])}
    past = rows(conn, """select id, exercise_key, status, submitted_at, checks from exercise_attempt where project_id=:p and user_id=:u
                         order by started_at desc""", p=p["id"], u=actor["id"])
    out = []
    sc = scenario_of(p)
    for e in EXERCISES:
        if e.scenario != sc:
            continue
        a = att.get(e.key)
        st = "unattempted" if not a else a["status"]
        passed = a and a["checks"] and all(c["passed"] for c in a["checks"])
        out.append(public(e) | {"status": st, "attempt_id": str(a["id"]) if a else None, "all_passed": bool(passed),
                                "attempts": [{"id": str(t["id"]), "status": t["status"], "submitted_at": t["submitted_at"],
                                              "passed": sum(1 for c in t["checks"] or [] if c["passed"]), "total": len(t["checks"] or [])}
                                             for t in past if t["exercise_key"] == e.key]})
    nxt = next((x for x in out if x["status"] in ("unattempted", "in_progress")), None)
    return {"exercises": out, "next": nxt, "competencies": COMPETENCIES, "competency_note": COMPETENCY_NOTE, "scenario": sc}


def get_attempt(conn, actor, attempt_id) -> dict:
    a = row(conn, "select * from exercise_attempt where id=cast(:i as uuid)", i=str(attempt_id))
    if not a:
        raise ApiError(404, "not_found", "Attempt not found.")
    core.load_project(conn, actor, a["project_id"])
    if a["user_id"] != actor["id"] and core.role_in(conn, actor, a["workspace_id"]) != "owner":
        raise ApiError(403, "access_denied", "This attempt belongs to someone else.")
    e = BY_KEY[a["exercise_key"]]
    a["exercise"] = public(e)
    a["hints"] = [{"n": i + 1, "text": e.hints[i]} for i in a["hints_used"] if i < len(e.hints)]
    a["reviewer"] = scalar(conn, "select handle from app_user where id=:i", i=a["reviewer_id"]) if a["reviewer_id"] else None
    a["learner"] = scalar(conn, "select handle from app_user where id=:i", i=a["user_id"])
    return a


def start(conn: Connection, actor: dict, project_id, key: str) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    if key not in BY_KEY:
        raise ApiError(404, "not_found", "Unknown exercise.")
    if not is_lab_project(conn, p):
        raise ApiError(422, "not_a_lab_project", "Guided practice runs on the Delta Property Services case.")
    if BY_KEY[key].scenario != scenario_of(p):
        raise ApiError(422, "wrong_scenario", "This exercise belongs to the other practice project.")
    cur = row(conn, """select id from exercise_attempt where project_id=:p and user_id=:u and exercise_key=:k and status='in_progress'
                       order by started_at desc limit 1""", p=p["id"], u=actor["id"], k=key)
    if cur:
        return get_attempt(conn, actor, cur["id"])
    a = row(conn, """insert into exercise_attempt(workspace_id, project_id, user_id, exercise_key, scenario_key)
                     values (:w,:p,:u,:k,:s) returning id""",
            w=p["workspace_id"], p=p["id"], u=actor["id"], k=key, s=BY_KEY[key].scenario)
    core.audit(conn, actor, p["workspace_id"], p["id"], "practice", "attempt", a["id"], f"Started exercise: {BY_KEY[key].title}")
    return get_attempt(conn, actor, a["id"])


def hint(conn, actor, attempt_id, n: int) -> dict:
    """Hints are numbered from 1 in the API and the UI; hints_used stores their 0-based index."""
    a = get_attempt(conn, actor, attempt_id)
    e = BY_KEY[a["exercise_key"]]
    i = n - 1
    if i < 0 or i >= len(e.hints):
        raise ApiError(404, "no_hint", "No more hints." if e.hints else "This exercise has no hints by design.")
    if i not in a["hints_used"]:
        conn.execute(__import__("sqlalchemy").text("update exercise_attempt set hints_used = array_append(hints_used, :n) where id=:i"),
                     dict(n=i, i=a["id"]))
    return {"n": n, "text": e.hints[i]}


def run_checks(conn, actor, attempt_id) -> dict:
    a = get_attempt(conn, actor, attempt_id)
    p = core.load_project(conn, actor, a["project_id"])
    e = BY_KEY[a["exercise_key"]]
    res = e.checks(conn, actor, p, a)
    if a["status"] != "reviewed":
        conn.execute(__import__("sqlalchemy").text("update exercise_attempt set checks=cast(:c as jsonb) where id=:i"),
                     dict(c=jsonb(res), i=a["id"]))
    return {"checks": res, "passed": sum(1 for c in res if c["passed"]), "total": len(res)}


def _artefact_refs(conn, pid, e: Exercise):
    refs = []
    for t in e.artefacts:
        for x in artefacts(conn, pid, t)[:1]:
            refs.append({"stable_id": x["stable_id"], "object_id": str(x["id"]), "revision_no": x["revision_no"], "template": t})
    return refs


def submit(conn, actor, attempt_id, rationale: str, assistance: str = "", next_improvement: str = "") -> dict:
    a = get_attempt(conn, actor, attempt_id)
    if a["user_id"] != actor["id"]:
        raise ApiError(403, "not_yours", "Only the learner can submit.")
    e = BY_KEY[a["exercise_key"]]
    if len((rationale or "").strip()) < e.min_rationale:
        raise ApiError(422, "rationale_too_short", f"Explain the trade-off in at least {e.min_rationale} characters.")
    res = run_checks(conn, actor, attempt_id)
    refs = _artefact_refs(conn, a["project_id"], e)
    conn.execute(__import__("sqlalchemy").text("""update exercise_attempt set status='submitted', submitted_at=now(), rationale=:r,
                     assistance=:as_, next_improvement=:n, artefacts=cast(:art as jsonb) where id=:i"""),
                 dict(r=rationale.strip(), as_=assistance, n=next_improvement, art=jsonb(refs), i=a["id"]))
    p = core.load_project(conn, actor, a["project_id"])
    core.audit(conn, actor, p["workspace_id"], p["id"], "practice", "attempt", a["id"],
               f"Submitted exercise: {e.title} ({res['passed']}/{res['total']} checks)")
    return get_attempt(conn, actor, attempt_id)


def review(conn, actor, attempt_id, scores: dict, comment: str) -> dict:
    """Record a rubric review. A self-review is labelled; it never counts as independent."""
    a = get_attempt(conn, actor, attempt_id)
    if a["status"] == "in_progress":
        raise ApiError(422, "not_submitted", "Submit the attempt before review.")
    e = BY_KEY[a["exercise_key"]]
    sc = {k: int(v) for k, v in (scores or {}).items() if k in e.rubric and str(v).isdigit() and 0 <= int(v) <= 3}
    kind = "self_review" if actor["id"] == a["user_id"] else "independent"
    simulated = bool(scalar(conn, "select simulated from app_user where id=:i", i=actor["id"]))
    if simulated:
        kind = "simulated_review"
    rv = {"kind": kind, "scores": sc, "comment": comment, "reviewer": actor["handle"], "rubric": e.rubric,
          "note": {"self_review": "Self-review: does not count as independent review.",
                   "simulated_review": "Simulated persona: not a real reviewer.",
                   "independent": "Reviewed by another local user."}[kind]}
    conn.execute(__import__("sqlalchemy").text("""update exercise_attempt set status='reviewed', review=cast(:r as jsonb), reviewer_id=:u,
                     reviewed_at=now() where id=:i"""), dict(r=jsonb(rv), u=actor["id"], i=a["id"]))
    # the review itself can be what a check asks for (module 05); everything else stays as it was at submission
    fresh = get_attempt(conn, actor, attempt_id)
    if any(c["id"] == "review" for c in fresh["checks"] or []):
        checks = [c | {"passed": True, "detail": rv["note"]} if c["id"] == "review" else c for c in fresh["checks"]]
        conn.execute(__import__("sqlalchemy").text("update exercise_attempt set checks=cast(:c as jsonb) where id=:i"),
                     dict(c=jsonb(checks), i=a["id"]))
    return get_attempt(conn, actor, attempt_id)


def critique(conn, actor, attempt_id) -> dict:
    """Optional critique after submission. Deterministic checklist, labelled as automated: no model is called."""
    a = get_attempt(conn, actor, attempt_id)
    if a["status"] == "in_progress":
        raise ApiError(422, "not_submitted", "Critique is offered after you submit, so the first attempt stays yours.")
    e = BY_KEY[a["exercise_key"]]
    notes = []
    failed = [c for c in a["checks"] if not c["passed"]]
    if failed:
        notes.append(f"{len(failed)} check(s) still fail: " + "; ".join(c["label"] for c in failed[:4]) + ".")
    r = a["rationale"].lower()
    for word, tip in [("because", "Your rationale states no cause ('because …')."),
                      ("risk", "Name at least one remaining risk."),
                      ("instead", "Say what you chose not to do, and why.")]:
        if word not in r:
            notes.append(tip)
    if a["hints_used"]:
        notes.append(f"You used {len(a['hints_used'])} hint(s); try the transfer scenario without hints.")
    for crit in e.rubric:
        notes.append(f"Rubric: {crit}. Does your rationale show this?")
    out = {"kind": "automated_checklist", "label": "Automated checklist critique (no model). Not part of your evidence.",
           "notes": notes}
    conn.execute(__import__("sqlalchemy").text("update exercise_attempt set critique=cast(:c as jsonb) where id=:i"),
                 dict(c=jsonb(out), i=a["id"]))
    return out


def tree_test_payload(payload: dict) -> dict:
    """Totals are computed here from the recorded goals, so a summary can never disagree with its paths."""
    goals = payload.get("goals")
    if payload.get("tree") not in ("task", "department") or not isinstance(goals, list) or not 1 <= len(goals) <= 10:
        raise ApiError(422, "invalid_tree_test", "A tree test names its tree (task or department) and one to ten goals.")
    clean = []
    for g in goals:
        try:
            clean.append({"goal": str(g["goal"])[:300], "target": str(g["target"])[:40], "path": [str(x)[:200] for x in g["path"]][:100],
                          "completed": bool(g["completed"]), "wrong_turns": max(0, int(g["wrong_turns"])),
                          "seconds": max(0.0, round(float(g["seconds"]), 1))})
        except (KeyError, TypeError, ValueError):
            raise ApiError(422, "invalid_tree_test", "Each goal needs goal, target, path, completed, wrong_turns and seconds.")
    return {"tree": payload["tree"], "artefact": str(payload.get("artefact") or "")[:40], "goals": clean,
            "completed": sum(g["completed"] for g in clean), "wrong_turns": sum(g["wrong_turns"] for g in clean),
            "seconds": round(sum(g["seconds"] for g in clean), 1)}


def record_event(conn, actor, project_id, kind: str, payload: dict, attempt_id=None) -> dict:
    p = core.load_project(conn, actor, project_id)
    if kind not in ("tree_test", "trace", "invalid_edge", "view_concept"):
        raise ApiError(422, "invalid_event", "Unknown event kind.")
    if kind == "tree_test":
        payload = tree_test_payload(payload)
    r = row(conn, """insert into lab_event(project_id, user_id, attempt_id, kind, payload) values (:p,:u,cast(:a as uuid),:k,cast(:pl as jsonb))
                     returning id, created_at""", p=p["id"], u=actor["id"], a=str(attempt_id) if attempt_id else None, k=kind, pl=jsonb(payload))
    return {"id": str(r["id"]), "created_at": r["created_at"]}
