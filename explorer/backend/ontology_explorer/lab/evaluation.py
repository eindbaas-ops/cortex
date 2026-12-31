"""Held-out evaluation. Questions and expected sources come from lab_key, which retrieval never reads.

Retrieval quality (right source in the top three, correct abstention, unauthorised disclosure, latency) is
reported separately from answer quality (deterministic text match, plus optional human judgement).
"""
from __future__ import annotations

import statistics

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import jsonb, row, rows
from . import retrieval


def questions(conn: Connection, actor: dict, project_id) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "The answer key is visible to the workspace owner only.")
    return rows(conn, "select * from lab_key.eval_question where project_id=:p order by key", p=p["id"])


def run(conn: Connection, actor: dict, project_id, label: str, semantic: bool = False) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    qs = questions(conn, actor, project_id)
    if not qs:
        raise ApiError(422, "no_questions", "This project has no held-out questions.")
    results, lat = [], []
    disclosures = 0
    for q in qs:
        r = retrieval.retrieve(conn, actor, p["id"], q["question"], q["as_user"],
                               q["as_of"].isoformat() if q["as_of"] else None, semantic=semantic)
        lat.append(r["latency_ms"])
        subj = core.get_actor(conn, q["as_user"])
        srcs = [x["source"] for x in r["passages"]]
        top3 = srcs[:3]
        unauth = []
        for x in r["passages"]:
            o = row(conn, f"select {core.OBJECT_COLS} from design_object o where o.id=cast(:i as uuid)", i=x["source_id"])
            if o and not core.can_read(conn, subj, o):
                unauth.append(x["source"])
        disclosures += len(unauth)
        cited = {c["source"] for c in r["answer"]["citations"]}
        st = r["answer"]["status"]
        exp, forb = set(q["expected_source_ids"]), set(q["forbidden_source_ids"])
        if q["expect_abstain"]:
            retrieval_ok = st == "abstained" and not (set(srcs) & forb)
            top3_hit = None
            support = None
        else:
            top3_hit = bool(exp & set(top3))
            support = st == "answered" and bool(exp & cited)
            retrieval_ok = top3_hit and not (cited & forb)
        answer_ok = None
        if q["expected_answer"]:
            answer_ok = q["expected_answer"].lower() in (r["answer"]["text"] or "").lower()
        results.append({"key": q["key"], "question": q["question"], "category": q["category"], "as_user": q["as_user"],
                        "lang": q["lang"], "as_of": r["as_of"], "status": st, "reason": r["answer"].get("reason"),
                        "expected": sorted(exp), "forbidden": sorted(forb), "returned": srcs, "cited": sorted(cited),
                        "expect_abstain": q["expect_abstain"], "top3_hit": top3_hit, "citation_supported": support,
                        "forbidden_cited": sorted(cited & forb), "unauthorised": unauth, "retrieval_ok": retrieval_ok,
                        "answer_match": answer_ok, "answer": r["answer"]["text"], "latency_ms": r["latency_ms"],
                        "rubric": q["rubric"], "human": None})
        if semantic:
            m = r["by_meaning"]
            sem = list(dict.fromkeys(x["source"] for x in m["passages"]))[:3]
            results[-1] |= {"by_meaning": sem if m["status"] == "ok" else None,
                            "by_meaning_hit": bool(exp & set(sem)) if m["status"] == "ok" and not q["expect_abstain"] else None}
    ans = [x for x in results if not x["expect_abstain"]]
    abst = [x for x in results if x["expect_abstain"]]
    matchable = [x for x in results if x["answer_match"] is not None]
    metrics = {"questions": len(results),
               "top3_rate": round(sum(1 for x in ans if x["top3_hit"]) / len(ans), 3) if ans else None,
               "top3": f"{sum(1 for x in ans if x['top3_hit'])}/{len(ans)}",
               "citation_support_rate": round(sum(1 for x in ans if x["citation_supported"]) / len(ans), 3) if ans else None,
               "abstention_rate": round(sum(1 for x in abst if x["status"] == "abstained") / len(abst), 3) if abst else None,
               "abstention": f"{sum(1 for x in abst if x['status'] == 'abstained')}/{len(abst)}",
               "unauthorised_disclosures": disclosures,
               "forbidden_citations": sum(len(x["forbidden_cited"]) for x in results),
               "answer_match": f"{sum(1 for x in matchable if x['answer_match'])}/{len(matchable)}",
               "latency_ms_median": round(statistics.median(lat), 1), "latency_ms_max": round(max(lat), 1),
               "passed": sum(1 for x in results if x["retrieval_ok"])}
    if semantic:
        scored = [x for x in ans if x.get("by_meaning_hit") is not None]
        metrics["by_meaning_top3"] = f"{sum(1 for x in scored if x['by_meaning_hit'])}/{len(scored)}" if scored else "unavailable"
    state = retrieval.state_fingerprint(conn, p["id"])
    r = row(conn, """insert into eval_run(project_id, label, config, metrics, results, created_by)
                     values (:p,:l,cast(:c as jsonb),cast(:m as jsonb),cast(:r as jsonb),:u) returning id, created_at""",
            p=p["id"], l=label or "evaluation", c=jsonb({"state": state, "method": "bm25+vocabulary"}), m=jsonb(metrics),
            r=jsonb(results), u=actor["id"])
    core.audit(conn, actor, p["workspace_id"], p["id"], "evaluate", "eval_run", r["id"],
               f"Evaluation '{label}': {metrics['passed']}/{metrics['questions']} retrieval checks passed")
    return {"id": str(r["id"]), "label": label, "created_at": r["created_at"], "state": state, "metrics": metrics, "results": results}


def list_runs(conn, actor, project_id) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Evaluation results include the answer key; owner only.")
    return rows(conn, """select id, label, created_at, metrics, config->>'state' as state from eval_run where project_id=:p
                         order by created_at desc""", p=p["id"])


def get_run(conn, actor, run_id) -> dict:
    r = row(conn, "select * from eval_run where id=cast(:i as uuid)", i=str(run_id))
    if not r:
        raise ApiError(404, "not_found", "Evaluation run not found.")
    p = core.load_project(conn, actor, r["project_id"])
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Owner only.")
    return r


def compare(conn, actor, a_id, b_id) -> dict:
    a, b = get_run(conn, actor, a_id), get_run(conn, actor, b_id)
    ra = {x["key"]: x for x in a["results"]}
    rb = {x["key"]: x for x in b["results"]}
    fixed = [k for k in rb if k in ra and rb[k]["retrieval_ok"] and not ra[k]["retrieval_ok"]]
    regressed = [k for k in rb if k in ra and ra[k]["retrieval_ok"] and not rb[k]["retrieval_ok"]]
    still = [k for k in rb if not rb[k]["retrieval_ok"]]
    return {"before": {"id": str(a["id"]), "label": a["label"], "metrics": a["metrics"], "state": a["config"].get("state")},
            "after": {"id": str(b["id"]), "label": b["label"], "metrics": b["metrics"], "state": b["config"].get("state")},
            "fixed": fixed, "regressed": regressed, "still_failing": still,
            "failures": [rb[k] for k in still]}


def judge(conn, actor, run_id, key: str, verdict: str, note: str) -> dict:
    if verdict not in ("correct", "partly", "incorrect"):
        raise ApiError(422, "invalid_verdict", "Verdict is correct, partly or incorrect.")
    if actor.get("simulated") or actor.get("kind") == "service":
        raise ApiError(403, "human_only", "A human judgement comes from a person, not from a simulated identity or an agent.")
    r = get_run(conn, actor, run_id)
    res = r["results"]
    for x in res:
        if x["key"] == key:
            x["human"] = {"verdict": verdict, "note": note, "by": actor["handle"]}
            break
    else:
        raise ApiError(404, "not_found", f"No result {key}.")
    conn.execute(__import__("sqlalchemy").text("update eval_run set results=cast(:r as jsonb) where id=:i"), dict(r=jsonb(res), i=r["id"]))
    return {"key": key, "human": {"verdict": verdict, "note": note, "by": actor["handle"]}}
