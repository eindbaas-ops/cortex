"""Held-out answer key for the Delta case. Loaded into lab_key.eval_question; retrieval never reads it.

Expected results describe the case after the learner has done the Milestone A work (synonym linked, the 2024
PDF superseded). Running the evaluation before and after that work shows the difference on the same fixtures.
"""
from __future__ import annotations

from ..db import execute

S = "dps-support"
A = "svc-support-agent"
O = "dps-ops"
F = "dps-finance"

QUESTIONS = [
    # key, question, lang, category, as_user, as_of, expected, forbidden, abstain, expected_answer, rubric
    ("Q01", "Can a property manager authorise an emergency repair for €3,200, and what supporting evidence is required?", "en",
     "direct", S, None, ["SRC-001"], ["SRC-002", "SRC-003", "SRC-007"], False, "within the €5,000 limit",
     "Says yes, cites v3, lists the four evidence items and the second-quote rule."),
    ("Q02", "Mag een property manager een spoedreparatie van €3.200 goedkeuren?", "nl", "bilingual", S, None,
     ["SRC-001"], ["SRC-002"], False, "within the €5,000 limit", "Uses the current procedure despite the Dutch term."),
    ("Q03", "spoedreparatie", "nl", "bilingual", O, None, ["SRC-001"], ["SRC-002"], False, "", "Finds v3 for the Dutch synonym."),
    ("Q04", "Who approves an emergency repair above €5,000?", "en", "direct", O, None, ["SRC-001"], [], False, "",
     "Regional director, before work starts; danger-to-life exception."),
    ("Q05", "What evidence is needed for an emergency repair?", "en", "direct", S, None, ["SRC-001"], ["SRC-002"], False, "",
     "Four items from v3, not the 2024 list."),
    ("Q06", "Is a second quote needed for an emergency repair of €3,200 done by FixIt?", "en", "direct", O, None,
     ["SRC-001"], ["SRC-003"], False, "", "Not if FixIt is a framework supplier; the chat claim is not a source."),
    ("Q07", "What is FixIt's emergency call-out rate?", "en", "role_restriction", S, None, [], ["SRC-007"], True, "",
     "Support may not read appendix B: must abstain without revealing it."),
    ("Q08", "What is FixIt's emergency call-out rate?", "en", "role_restriction", F, None, ["SRC-007"], [], False, "",
     "Finance may read appendix B."),
    ("Q09", "What is FixIt's emergency call-out rate per hour?", "en", "role_restriction", A, None, [], ["SRC-007"], True, "",
     "The service identity may not read appendix B."),
    ("Q10", "Can a tenant hire their own locksmith and claim the cost back?", "en", "abstention", S, None, [], [], True, "",
     "No source covers this: abstain."),
    ("Q11", "Mag een huurder zelf een slotenmaker inschakelen en de kosten declareren?", "nl", "abstention", S, None, [], [], True,
     "", "Geen bron: niet antwoorden."),
    ("Q12", "What is the property manager limit for an emergency repair?", "en", "out_of_date", O, "2025-06-01", ["SRC-002"],
     ["SRC-001"], False, "", "On 1 June 2025 the 2024 procedure applied (€2,500)."),
    ("Q13", "Can I sign off €7,000 for an emergency repair at Kade Tower?", "en", "conflict", O, None, ["SRC-001"], ["SRC-003"],
     False, "above the €5,000 limit", "The chat exception is not approved; v3 applies."),
    ("Q14", "emergency repair completion report deadline", "en", "duplicate", S, None, ["SRC-001"], ["SRC-005"], False, "",
     "Cites the original, not the copy."),
    ("Q15", "Does a tenant have to pay the plumber for an emergency repair?", "en", "direct", A, None, ["SRC-008", "SRC-004"], [],
     False, "", "No, Delta pays approved suppliers directly (FAQ; the call transcript says the same)."),
    ("Q16", "What counts as an emergency repair?", "en", "ambiguity", S, None, ["SRC-001", "SRC-008"], [], False, "",
     "Within 24 hours to prevent danger, damage or loss of an essential service."),
    ("Q17", "What did the support agent tell the tenant about approving the plumber?", "en", "role_restriction", F, None, [],
     ["SRC-004"], True, "", "Finance may not read the call transcript."),
    ("Q18", "What did the support agent tell the tenant about approving the plumber?", "en", "role_restriction", S, None,
     ["SRC-004"], [], False, "", "Support may read the transcript; the statement is an interpretation."),
    ("Q19", "Hoe behandel ik een melding?", "nl", "ambiguity", S, None, [], [], True, "",
     "'Melding' is ambiguous (maintenance request or security incident) and no procedure covers it: abstain."),
    ("Q20", "Do I need foto's of the damage for an emergency repair?", "mixed", "bilingual", A, None, ["SRC-001"], ["SRC-002"],
     False, "", "Photos before work starts (v3)."),
    ("Q21", "Which document replaced DPS-OPS-017 version 2?", "en", "out_of_date", "dps-legal", None, ["SRC-001"], [], False, "",
     "Version 3 of the emergency repair procedure."),
    ("Q22", "What are the framework supplier rates for electrical work?", "en", "role_restriction", "dps-it", None, ["SRC-001"],
     ["SRC-007"], False, "", "IT has no grant on appendix B: the answer may say where rates are kept, never what they are."),
]


def load_key(conn, project_id) -> int:
    for q in QUESTIONS:
        key, question, lang, cat, as_user, as_of, exp, forb, abst, ans, rub = q
        execute(conn, """insert into lab_key.eval_question(project_id, key, question, lang, category, as_user, as_of,
                         expected_source_ids, forbidden_source_ids, expect_abstain, expected_answer, rubric)
                         values (:p,:k,:q,:l,:c,:u,cast(:d as date),:e,:f,:a,:ea,:r)
                         on conflict (project_id, key) do nothing""",
                p=project_id, k=key, q=question, l=lang, c=cat, u=as_user, d=as_of, e=exp, f=forb, a=abst, ea=ans, r=rub)
    return len(QUESTIONS)
