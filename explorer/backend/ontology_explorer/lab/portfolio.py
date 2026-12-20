"""Skills and evidence, onboarding sessions, scale test and the private case-study export."""
from __future__ import annotations

import hashlib
import json
import random
import re
import statistics
import time

from sqlalchemy.engine import Connection

from .. import core
from ..core import ApiError
from ..db import execute, jsonb, row, rows, scalar
from . import exercises as X
from . import templates as T

STATES = ["unattempted", "practised", "validated_on_fixtures", "independently_reviewed", "demonstrated_with_real_users"]


def skills(conn: Connection, actor: dict, project_id) -> dict:
    p = core.load_project(conn, actor, project_id)
    # Attempts from every practice project in this workspace, so transfer work counts next to the first case.
    latest = {a["exercise_key"]: a for a in rows(conn, """select distinct on (exercise_key) * from exercise_attempt
               where workspace_id=:w and user_id=:u order by exercise_key, started_at desc""", w=p["workspace_id"], u=actor["id"])}
    observed = rows(conn, "select * from onboarding_session where project_id=:p and mode='observed' and consent", p=p["id"])
    out = []
    for c in X.COMPETENCIES:
        exs = [e for e in X.EXERCISES if c["key"] in e.competencies]
        items, best = [], 0
        for e in exs:
            a = latest.get(e.key)
            if not a:
                st = "unattempted"
            elif a["status"] == "in_progress":
                st = "unattempted"
            else:
                st = "practised"
                if a["checks"] and all(x["passed"] for x in a["checks"]):
                    st = "validated_on_fixtures"
                    if (a["review"] or {}).get("kind") == "independent":
                        st = "independently_reviewed"
            best = max(best, STATES.index(st))
            failed = [x["label"] for x in (a["checks"] if a else []) if not x["passed"]]
            items.append({"exercise": e.key, "title": e.title, "state": st, "artefacts": (a or {}).get("artefacts") or [],
                          "verification": "automated checks on fixtures" + (" + rubric review" if a and a["review"] else ""),
                          "review": (a or {}).get("review"), "gaps": failed,
                          "next": ("Start the exercise" if not a else "Fix: " + failed[0] if failed else
                                   ("Ask someone else to review it" if st == "validated_on_fixtures" else
                                    "Try the transfer scenario" if st == "independently_reviewed" else "Submit with a rationale"))})
        adoption = "demonstrated_with_real_users" if (c["key"] in ("enablement", "communication") and observed) else "none recorded"
        out.append({**c, "technical_state": STATES[best], "adoption_state": adoption, "exercises": items})
    return {"competencies": out, "states": STATES, "note": X.COMPETENCY_NOTE,
            "disclaimer": "Completion and check results are practice evidence on synthetic fixtures. They do not show "
                          "professional experience. Adoption is only counted from observed, consented sessions."}


# ---------------------------------------------------------------- onboarding sessions

def record_session(conn, actor, project_id, body: dict) -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    mode = body.get("mode")
    if mode not in ("solo_simulation", "observed"):
        raise ApiError(422, "invalid_mode", "Mode is solo_simulation or observed.")
    if mode == "observed" and not body.get("consent"):
        raise ApiError(422, "consent_required", "An observed session needs the participant's recorded consent.")
    code = str(body.get("participant_code") or "")[:40]
    if mode == "observed" and not re.fullmatch(r"P-[A-Z0-9]{2,10}", code):
        raise ApiError(422, "anonymise", "Use an anonymous participant code such as P-01, never a name.")
    r = row(conn, """insert into onboarding_session(project_id, mode, consent, participant_code, duration_s, completed, errors,
                     questions, assistance, tasks, recorded_by) values (:p,:m,:c,:pc,:d,:co,:e,:q,:a,cast(:t as jsonb),:u) returning id""",
            p=p["id"], m=mode, c=bool(body.get("consent")), pc=code or ("SOLO" if mode == "solo_simulation" else ""),
            d=int(body.get("duration_s") or 0) or None, co=bool(body.get("completed")), e=int(body.get("errors") or 0),
            q=[str(x)[:300] for x in body.get("questions") or []][:30], a=[str(x)[:300] for x in body.get("assistance") or []][:30],
            t=jsonb(body.get("tasks") or []), u=actor["id"])
    core.audit(conn, actor, p["workspace_id"], p["id"], "practice", "onboarding", r["id"],
               f"Recorded onboarding session ({'solo simulation' if mode == 'solo_simulation' else 'observed, consented'})")
    return {"id": str(r["id"])}


def sessions(conn, actor, project_id) -> list[dict]:
    p = core.load_project(conn, actor, project_id)
    return rows(conn, "select * from onboarding_session where project_id=:p order by started_at desc", p=p["id"])


# ---------------------------------------------------------------- scale test

def scale_test(conn, actor, sources_n: int = 1000, passages_per: int = 3, queries: int = 20) -> dict:
    sources_n = max(10, min(int(sources_n), 20000))
    passages_per = max(1, min(int(passages_per), 10))
    ws = row(conn, "select * from workspace where slug='example-scale'")
    if not ws:
        execute(conn, "insert into workspace(slug, name, kind, is_example) values ('example-scale','Synthetic scale test','research',true)")
        ws = row(conn, "select * from workspace where slug='example-scale'")
        execute(conn, "insert into membership(workspace_id, user_id, role) values (:w,:u,'owner') on conflict do nothing", w=ws["id"], u=actor["id"])
    if core.role_in(conn, actor, ws["id"]) != "owner":
        raise ApiError(403, "owner_only", "Owner only.")
    from . import delta_seed
    execute(conn, "set local explorer.allow_purge = 'on'")
    execute(conn, "delete from project where workspace_id=:w", w=ws["id"])
    p = core.create_project(conn, actor, ws["id"], "SCALE", f"Synthetic scale test ({sources_n} sources)",
                            "Generated records for measuring performance. Not organisational data.")
    rnd = random.Random(42)
    vocab_words = ("repair leak heating lift roof window door lock power water boiler drain facade elevator roofing "
                   "invoice supplier quote approval tenant contract inspection safety fire alarm meter").split()
    t0 = time.perf_counter()
    for i in range(1, sources_n + 1):
        sid = f"SRC-{i:05d}"
        text = [" ".join(rnd.choice(vocab_words) for _ in range(40)) for _ in range(passages_per)]
        h = hashlib.sha256("\n\n".join(text).encode()).hexdigest()
        attrs = {"lifecycle": "approved", "authority": "unknown", "sensitivity": "internal", "language": "en",
                 "content_sha256": h, "effective_from": "2026-01-01", "fixture": True}
        o = row(conn, """insert into design_object(workspace_id, project_id, type_key, stable_id, title, status, attributes, is_example,
                         created_by, updated_by) values (:w,:p,'source',:s,:t,'open',cast(:a as jsonb),true,:u,:u) returning id""",
                w=ws["id"], p=p["id"], s=sid, t=f"Synthetic document {i}", a=jsonb(attrs), u=actor["id"])
        execute(conn, """insert into object_revision(object_id, revision_no, title, status, attributes, actor_id, reason)
                         values (:o,1,:t,'open',cast(:a as jsonb),:u,'Generated')""", o=o["id"], t=f"Synthetic document {i}", a=jsonb(attrs), u=actor["id"])
        for n, body in enumerate(text, 1):
            execute(conn, """insert into source_passage(object_id, revision_no, ordinal, locator, body, lang, content_sha256)
                             values (:o,1,:n,:l,:b,'en',:h)""", o=o["id"], n=n, l=f"§{n}", b=body, h=hashlib.sha256(body.encode()).hexdigest())
    gen_s = time.perf_counter() - t0
    from . import retrieval
    lat_r, lat_s = [], []
    for _ in range(queries):
        q = " ".join(rnd.choice(vocab_words) for _ in range(4))
        t1 = time.perf_counter()
        retrieval.retrieve(conn, actor, p["id"], q)
        lat_r.append((time.perf_counter() - t1) * 1000)
        t1 = time.perf_counter()
        core.search(conn, actor, q.split()[0], p["id"])
        lat_s.append((time.perf_counter() - t1) * 1000)

    def pct(v, q):
        v = sorted(v)
        return round(v[min(len(v) - 1, int(q * len(v)))], 1)
    res = {"sources": sources_n, "passages": sources_n * passages_per, "queries": queries, "generate_s": round(gen_s, 2),
           "retrieval_ms": {"p50": pct(lat_r, .5), "p95": pct(lat_r, .95), "max": round(max(lat_r), 1)},
           "search_ms": {"p50": pct(lat_s, .5), "p95": pct(lat_s, .95)},
           "label": "SYNTHETIC SCALE on this machine. Not an organisational deployment: no real documents, users, "
                    "permissions mix or concurrency.", "project_id": str(p["id"])}
    row(conn, "insert into lab_event(project_id, user_id, kind, payload) values (:p,:u,'scale_test',cast(:pl as jsonb)) returning id",
        p=p["id"], u=actor["id"], pl=jsonb(res))
    return res


# ---------------------------------------------------------------- case study export

REDACT = [(re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"), "e-mail address"),
          (re.compile(r"(xox[abpr]-[A-Za-z0-9-]{6,}|Bearer\s+[A-Za-z0-9._-]{12,})"), "token"),
          (re.compile(r"\b(?:\+?\d[\d \-]{8,}\d)\b"), "phone-like number"),
          (re.compile(r"/Users/[A-Za-z0-9._-]+"), "local path")]


def case_study(conn, actor, project_id, redact: bool = False) -> dict:
    from . import evaluation, governance, quality, retrieval, vocab
    p = core.load_project(conn, actor, project_id)
    if core.role_in(conn, actor, p["workspace_id"]) != "owner":
        raise ApiError(403, "owner_only", "Only the owner can export the case study.")
    lines = [f"# Case study: {p['name']}", "", "Private draft. Fictional case (Delta Property Services); synthetic content.",
             "Simulated identities and reviews are labelled. Nothing here is organisational approval.", ""]
    v = vocab.vocabulary(conn, actor, p["id"])
    lines += ["## Vocabulary (diagram)", "", "```mermaid", "graph BT"]
    ids = {c["id"]: c["stable_id"] for c in v["concepts"]}
    for c in v["concepts"]:
        lines.append(f'  {c["stable_id"].replace("-", "")}["{c["title"]}"]')
    for l in v["links"]:
        if l["type_key"] == "broader" and l["source_id"] in ids and l["target_id"] in ids:
            lines.append(f'  {ids[l["source_id"]].replace("-", "")} --> {ids[l["target_id"]].replace("-", "")}')
    lines += ["```", "", f"Open vocabulary issues: {v['issues']['total']}.", ""]
    for t in ("policy", "procedure", "style_guide", "access_matrix", "decision_record", "onboarding_kit", "fit_gap", "vendor_memo", "briefing"):
        for a in X.artefacts(conn, p["id"], t)[:1]:
            lines += [f"## {T.LABELS[t]} ({a['stable_id']}, revision {a['revision_no']})", ""]
            if a["attributes"].get("body"):
                lines += [a["attributes"]["body"].replace("\n## ", "\n### "), ""]
            st = a["attributes"].get("structured") or {}
            if st.get("rows"):
                cols = st.get("columns") or list(st["rows"][0].keys())
                lines += ["| " + " | ".join(cols) + " |", "|" + "---|" * len(cols)]
                lines += ["| " + " | ".join(str(r.get(c, "")).replace("|", "/") for c in cols) + " |" for r in st["rows"]]
                lines.append("")
    cmps = retrieval.list_comparisons(conn, actor, p["id"])
    if cmps:
        c = cmps[0]
        lines += ["## Before and after (same question, same identity)", "", f"Question: {c['before']['query']}", "",
                  f"- Before ({c['before']['status']}): {c['before']['text']}", f"- After ({c['after']['status']}): {c['after']['text']}",
                  f"- Note: {c['note']}", ""]
    try:
        runs = evaluation.list_runs(conn, actor, p["id"])
    except ApiError:
        runs = []
    if runs:
        m = runs[0]["metrics"]
        lines += ["## Evaluation (latest run)", "", f"Run '{runs[0]['label']}', state {runs[0]['state']}.", "",
                  f"- Correct source in top three: {m.get('top3')}", f"- Correct abstention: {m.get('abstention')}",
                  f"- Unauthorised disclosures: {m.get('unauthorised_disclosures')}", f"- Answer text match: {m.get('answer_match')}",
                  f"- Median latency: {m.get('latency_ms_median')} ms", ""]
        if len(runs) >= 2:
            cmp = evaluation.compare(conn, actor, runs[-1]["id"], runs[0]["id"])
            lines += [f"Fixed since first run: {', '.join(cmp['fixed']) or 'none'}. Regressions: {', '.join(cmp['regressed']) or 'none'}.", "",
                      "### Failure analysis", ""]
            for f in cmp["failures"][:10]:
                lines.append(f"- {f['key']} ({f['category']}, as {f['as_user']}): status {f['status']}, returned {', '.join(f['returned'][:3]) or 'nothing'}; expected {', '.join(f['expected']) or 'abstention'}.")
            lines.append("")
    q = quality.queue(conn, actor, p["id"])
    lines += ["## Quality measures", ""] + [f"- {m['label']}: {m['numerator']}/{m['denominator']}" for m in q["measures"]] + [""]
    pr = governance.latest_probe(conn, p["id"])
    if pr:
        lines += [f"Permission probe: {pr['checked']} checks across {len(pr['surfaces'])} surfaces, {pr['leaks']} leaks.", ""]
    lines += ["## Workflow", "", "n8n demonstration workflow: `examples/n8n/delta-ingest-demo.json` (posts synthetic items to the "
              "local webhook; unexecuted unless an n8n instance imported it). Offline equivalent: `scripts/explorer ingest-demo`.", "",
              "## Remaining limitations", "", "- Identities are simulated; there is no real authentication.",
              "- Retrieval is lexical with vocabulary expansion; no embeddings were used.",
              "- All sources are fixtures; no live SaaS connection was made.",
              "- Reviews by simulated personas or by the learner are not independent review.", "",
              "## Briefing outline for a department lead", "",
              "1. The problem: staff and agents answer from outdated or restricted documents.",
              "2. What we changed: one vocabulary, source authority, permission-aware retrieval, an evaluation set.",
              "3. What it means for your team: one current procedure, a named owner, a review date.",
              "4. Evidence: before/after on the same question; evaluation numbers above.",
              "5. Ask: name an owner and a steward for your content; agree the review cadence.", ""]
    md = "\n".join(lines)
    findings = []
    for rx, kind in REDACT:
        for m in rx.findall(md):
            findings.append({"kind": kind, "match": m if isinstance(m, str) else m[0]})
    if redact:
        for rx, kind in REDACT:
            md = rx.sub(f"[redacted {kind}]", md)
    data = {"project": {"key": p["key"], "name": p["name"]}, "vocabulary": {"concepts": len(v["concepts"]), "issues": v["issues"]},
            "quality": q["measures"], "comparisons": cmps[:3], "evaluation_runs": runs[:3], "probe": pr,
            "fictional": True, "redacted": redact}
    return {"markdown": md, "json": json.loads(json.dumps(data, default=str)), "redaction_findings": findings,
            "note": "Preview only. Nothing is published or sent; download the files if you want to share them."}
