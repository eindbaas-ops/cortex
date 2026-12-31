// Practice: guided exercises on the Delta case, artefacts, skills and evidence, onboarding sessions and the private case study.
// Learning records stay separate from operational approval: nothing here approves a source, policy or model.
import React, { useEffect, useState } from "react";
import { api } from "./api";
import { Linked, ParityTest, TableEditor, TextPreview, TreeEditor, TreeTest } from "./PracticeTools";
import { useProject } from "./Project";
import { ago, download, Empty, ErrorBox, href, Id, Loading, navigate, useApp, useAsync } from "./util";

export function useGuided() {
  const [on, setOn] = useState(() => localStorage.getItem("explorer.guided") !== "off");
  useEffect(() => {
    const f = () => setOn(localStorage.getItem("explorer.guided") !== "off");
    window.addEventListener("explorer-guided", f);
    return () => window.removeEventListener("explorer-guided", f);
  }, []);
  return { on, set: (b: boolean) => { localStorage.setItem("explorer.guided", b ? "on" : "off"); window.dispatchEvent(new Event("explorer-guided")); } };
}

const STATUS_LABEL: Record<string, string> = { unattempted: "not started", not_started: "not started", in_progress: "in progress", submitted: "submitted", reviewed: "reviewed" };

function Checks({ checks }: { checks: any[] }) {
  return (
    <ul className="checks">
      {checks.map((c) => <li key={c.id || c.label} className={c.passed ? "ok" : "no"}><span aria-hidden>{c.passed ? "✓" : "○"}</span> {c.label}{c.detail ? <span className="muted small"> · {c.detail}</span> : null}</li>)}
    </ul>
  );
}

// ---------------------------------------------------------------- guided panel shown above the lab views

export function GuidedPanel({ view }: { view: string }) {
  const P = useProject();
  const { toast } = useApp();
  const ex = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/exercises`), [P.project.id]);
  const [attempt, setAttempt] = useState<any>(null);
  const [checks, setChecks] = useState<any>(null);
  const list: any[] = ex.data?.exercises || [];
  const cur = list.find((e) => e.status === "in_progress" && e.view === view) || list.find((e) => e.status === "in_progress");
  // expanded where the exercise is worked on, a single line elsewhere
  const [open, setOpen] = useState(true);
  useEffect(() => { setOpen(!cur || cur.view === view); }, [view, cur?.key]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { setChecks(null); if (cur?.attempt_id) api.get(`/api/attempts/${cur.attempt_id}`).then(setAttempt).catch(() => {}); else setAttempt(null); }, [cur?.attempt_id, P.version]);
  if (!ex.data) return null;
  if (!cur) {
    const nxt = ex.data.next;
    return nxt ? (
      <div className="guided compact"><span className="muted small">Guided mode</span> <b>Next: {nxt.title}</b>
        <button className="btn btn-sm" onClick={() => navigate(href(P.project.id, "practice", { ex: nxt.key }))}>Open in Practice</button></div>
    ) : null;
  }
  const e = attempt?.exercise || cur;
  const hints: any[] = attempt?.hints || [];
  const runCheck = async () => { try { setChecks(await api.post(`/api/attempts/${cur.attempt_id}/check`)); } catch (er: any) { toast(er.message, "error"); } };
  const hint = async () => { try { await api.post(`/api/attempts/${cur.attempt_id}/hint/${hints.length + 1}`); setAttempt(await api.get(`/api/attempts/${cur.attempt_id}`)); } catch (er: any) { toast(er.message, "error"); } };
  return (
    <section className={`guided ${open ? "" : "compact"}`} aria-label="Guided exercise">
      <div className="row gap">
        <span className="pill pill-soft">Module {e.module}</span><b className="grow">{e.title}</b>
        {e.view !== view && <button className="btn btn-sm" onClick={() => P.setView(e.view)}>Go to {e.view}</button>}
        <button className="btn btn-sm" onClick={() => navigate(href(P.project.id, "practice", { ex: e.key }))}>Submit in Practice</button>
        <button className="btn btn-sm btn-ghost" onClick={() => setOpen(!open)} aria-expanded={open}>{open ? "Hide" : "Show"}</button>
      </div>
      {open && (
        <div className="guided-grid">
          <div><h3>Goal</h3><p>{e.goal}</p><h3>Situation</h3><p className="small"><Linked text={e.situation} /></p></div>
          <div><h3>{e.scenario === "transfer" ? "What you already know" : "Worked example"}</h3><p className="small">{e.example}</p><p className="small muted">{e.concept}</p></div>
          <div><h3>Task</h3><ol className="small">{(e.task || []).map((t: string, i: number) => <li key={i}><Linked text={t} /></li>)}</ol>
            {hints.map((h) => <p key={h.n} className="small hint">Hint {h.n}: <Linked text={h.text} /></p>)}
            <div className="row gap">{hints.length < (e.hint_count || 0) && <button className="btn btn-sm" onClick={hint}>Hint {hints.length + 1} of {e.hint_count}</button>}
              <button className="btn btn-sm btn-primary" onClick={runCheck}>Check my work</button></div>
            {checks && <><div className="small"><b>{checks.passed} of {checks.total} checks pass</b></div><Checks checks={checks.checks} /></>}
          </div>
        </div>
      )}
    </section>
  );
}

// ---------------------------------------------------------------- practice view

export function PracticeView() {
  const P = useProject();
  const tab = P.params.get("tab") || "exercises";
  const setTab = (t: string) => P.setView("practice", { tab: t });
  return (
    <div className="lab-view">
      <div className="toolbar">
        <div className="tabs inline" role="tablist">
          {[["exercises", "Exercises"], ["skills", "Skills and evidence"], ["onboarding", "Onboarding"], ["export", "Case study export"], ["scale", "Scale test"]].map(([k, l]) => (
            <button key={k} role="tab" aria-selected={tab === k} className={`tab ${tab === k ? "active" : ""}`} onClick={() => setTab(k)}>{l}</button>))}
        </div>
        <span className="muted small">Fictional case, synthetic content. Learning records never approve a production policy.</span>
      </div>
      <div className="scroll">
        {tab === "exercises" && <Exercises />}{tab === "skills" && <Skills />}{tab === "onboarding" && <Onboarding />}
        {tab === "export" && <CaseStudy />}{tab === "scale" && <Scale />}
      </div>
    </div>
  );
}

function Exercises() {
  const P = useProject();
  const { toast } = useApp();
  const ex = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/exercises`), [P.project.id, P.version]);
  const sel = P.params.get("ex");
  const [confirmReset, setConfirmReset] = useState(false);
  if (ex.error) return <div className="pad"><ErrorBox error={ex.error} onRetry={ex.reload} /></div>;
  if (!ex.data) return <div className="pad"><Loading /></div>;
  const list: any[] = ex.data.exercises;
  const e = list.find((x) => x.key === sel) || ex.data.next || list[0];
  const reset = async () => {
    try { const r = await api.post<any>(`/api/lab/case/reset`); toast("Practice case restored to its starting state"); setConfirmReset(false); navigate(href(r.projects?.[P.project.key] || r.project_id, "practice")); }
    catch (er: any) { toast(er.message, "error"); }
  };
  return (
    <div className="split-view">
      <aside className="split-list" aria-label="Exercises">
        {list.map((x) => (
          <button key={x.key} className={`list-row ${e?.key === x.key ? "active" : ""}`} onClick={() => P.setView("practice", { tab: "exercises", ex: x.key })}>
            <span className="pill">{x.module}</span><span className="grow ellipsis">{x.title}</span>
            <span className={`pill ${x.status === "reviewed" || x.status === "submitted" ? "pill-ok" : x.status === "in_progress" ? "pill-warn" : ""}`}>{STATUS_LABEL[x.status] || x.status.replace(/_/g, " ")}</span>
          </button>
        ))}
        {P.project.role === "owner" && (
          <div className="pad-sm">
            {confirmReset ? <div className="small col gap">Rebuild both practice projects (emergency repairs and the access-fob transfer) from scratch? Every change you made in them, including your practice attempts, is deleted. Other workspaces are not touched.
              <div className="row gap"><button className="btn btn-sm btn-danger" onClick={reset}>Reset case</button><button className="btn btn-sm" onClick={() => setConfirmReset(false)}>Keep</button></div></div>
              : <button className="btn btn-sm btn-ghost" onClick={() => setConfirmReset(true)}>Reset the case…</button>}
          </div>
        )}
      </aside>
      <div className="split-main">{e ? <ExerciseDetail key={e.key + (e.attempt_id || "")} e={e} onChanged={ex.reload} /> : <Empty title="No exercises" />}</div>
    </div>
  );
}

function ExerciseDetail({ e, onChanged }: { e: any; onChanged: () => void }) {
  const P = useProject();
  const { toast } = useApp();
  const [a, setA] = useState<any>(null);
  const [checks, setChecks] = useState<any>(null);
  const [form, setForm] = useState({ rationale: "", assistance: "", next_improvement: "" });
  const [scores, setScores] = useState<Record<string, number>>({});
  const [comment, setComment] = useState("");
  const load = async () => { if (e.attempt_id) { const x = await api.get<any>(`/api/attempts/${e.attempt_id}`); setA(x); setForm({ rationale: x.rationale || "", assistance: x.assistance || "", next_improvement: x.next_improvement || "" }); } };
  useEffect(() => { load().catch(() => {}); }, [e.attempt_id]); // eslint-disable-line react-hooks/exhaustive-deps
  const start = async () => { try { await api.post(`/api/projects/${P.project.id}/exercises/${e.key}/start`); onChanged(); } catch (er: any) { toast(er.message, "error"); } };
  const id = a?.id;
  const act = async (fn: () => Promise<any>, msg?: string) => { try { const r = await fn(); if (msg) toast(msg); await load(); onChanged(); return r; } catch (er: any) { toast(er.message, "error"); } };
  const status = a?.status || (e.status === "unattempted" ? "not_started" : e.status);
  const hints: any[] = a?.hints || [];
  return (
    <div className="pad col gap exercise">
      <div className="row gap wrap"><span className="pill pill-soft">Module {e.module}</span><h2>{e.title}</h2><span className="pill">{STATUS_LABEL[status]}</span>
        <span className="muted small">{e.competencies.join(" · ")}</span></div>
      <div className="two-col">
        <div><h3>Goal</h3><p>{e.goal}</p><h3>Situation</h3><p><Linked text={e.situation} /></p><h3>Why it matters</h3><p className="small">{e.concept}</p></div>
        <div><h3>{e.scenario === "transfer" ? "What you already know" : "Worked example (a different domain)"}</h3><p className="small">{e.example}</p>
          <h3>Task</h3><ol className="small">{e.task.map((t: string, i: number) => <li key={i}><Linked text={t} /></li>)}</ol>
          {e.view !== "practice" && <button className="btn btn-sm" onClick={() => P.setView(e.view)}>Work in {e.view} →</button>}</div>
      </div>
      {status === "not_started" ? <div><button className="btn btn-primary" onClick={start}>Start this exercise</button> <span className="muted small">Starting records the time; hints you open are recorded with your attempt.</span></div> : (
        <>
          <section>
            <div className="row gap">
              {hints.length < e.hint_count && status === "in_progress" && <button className="btn btn-sm" onClick={() => act(() => api.post(`/api/attempts/${id}/hint/${hints.length + 1}`))}>Show hint {hints.length + 1} of {e.hint_count}</button>}
              <button className="btn btn-sm btn-primary" onClick={async () => { try { setChecks(await api.post(`/api/attempts/${id}/check`)); } catch (er: any) { toast(er.message, "error"); } }}>Check my work</button>
            </div>
            {hints.map((h) => <p key={h.n} className="small hint">Hint {h.n}: <Linked text={h.text} /></p>)}
            {(checks || (a?.checks?.length ? { checks: a.checks, passed: a.checks.filter((c: any) => c.passed).length, total: a.checks.length } : null)) && (() => {
              const c = checks || { checks: a.checks, passed: a.checks.filter((x: any) => x.passed).length, total: a.checks.length };
              return <><div className="small mt"><b>{c.passed} of {c.total} checks pass</b> <span className="muted">(validated against the records, not a completion toggle)</span></div><Checks checks={c.checks} /></>;
            })()}
          </section>
          {e.artefacts.length > 0 && <Artefacts e={e} attempt={a} />}
          {e.key === "01-discovery" && <TreeTest />}{e.key === "12-platform" && <ParityTest />}{e.key === "11-enablement" && <Onboarding embedded />}
          {status === "in_progress" ? (
            <section className="col gap">
              <h3>Your rationale</h3>
              <textarea rows={4} placeholder="What did you decide, what did you trade off, and what risk remains?" value={form.rationale} onChange={(x) => setForm({ ...form, rationale: x.target.value })} />
              <div className="row gap"><input className="grow" placeholder="Help you used (people, documents, AI), if any" value={form.assistance} onChange={(x) => setForm({ ...form, assistance: x.target.value })} />
                <input className="grow" placeholder="What you would improve next" value={form.next_improvement} onChange={(x) => setForm({ ...form, next_improvement: x.target.value })} /></div>
              <div className="row gap"><span className="muted small">{form.rationale.trim().length} / {e.min_rationale} characters minimum</span><span className="grow" />
                <button className="btn btn-primary" disabled={form.rationale.trim().length < e.min_rationale} onClick={() => act(() => api.post(`/api/attempts/${id}/submit`, form), "Submitted. Your first attempt is kept as you wrote it.")}>Submit attempt</button></div>
            </section>
          ) : (
            <section className="col gap">
              <h3>Submitted {ago(a?.submitted_at)}</h3><p className="small">{a?.rationale}</p>
              {a?.critique ? <div className="preview small"><b>Automated checklist critique</b> <span className="muted">(no model is called)</span><ul>{(a.critique.notes || []).map((n: string, i: number) => <li key={i}>{n}</li>)}</ul></div>
                : <button className="btn btn-sm" onClick={() => act(() => api.post(`/api/attempts/${id}/critique`))}>Ask for a checklist critique</button>}
              {a?.review ? <div className="preview small"><b>{a.review.kind.replace("_", " ")}</b> by {a.review.reviewer}: {a.review.note}
                <div>{Object.entries(a.review.scores || {}).map(([k, v]) => <span key={k} className="pill">{k} {String(v)}/3</span>)}</div>{a.review.comment && <p>{a.review.comment}</p>}</div> : (
                <div className="col gap">
                  <h3>Rubric review</h3>
                  <p className="muted small">Reviewing your own attempt is labelled as a self-review. A simulated persona's review is labelled as simulated. Neither counts as independent.</p>
                  {e.rubric.map((r: string) => (
                    <div key={r} className="row gap small"><span className="grow">{r}</span>
                      {[0, 1, 2, 3].map((n) => <button key={n} className={`btn btn-sm ${scores[r] === n ? "on" : ""}`} onClick={() => setScores({ ...scores, [r]: n })} aria-label={`${r} ${n}`}>{n}</button>)}</div>))}
                  <input placeholder="Comment" value={comment} onChange={(x) => setComment(x.target.value)} />
                  <div><button className="btn btn-sm" onClick={() => act(() => api.post(`/api/attempts/${id}/review`, { scores, comment }), "Review recorded")}>Record review</button></div>
                </div>
              )}
              <div className="row gap"><button className="btn btn-sm" onClick={start}>Try again</button><span className="muted small">Starts a new attempt. This one stays as you submitted it.</span></div>
            </section>
          )}
          {e.attempts?.length > 1 && <section><h3>Attempts</h3><ul className="small">{e.attempts.map((t: any, i: number) => <li key={t.id}>Attempt {e.attempts.length - i}: {STATUS_LABEL[t.status]}{t.submitted_at ? ` ${ago(t.submitted_at)}` : ""}{t.total ? `, ${t.passed} of ${t.total} checks` : ""}</li>)}</ul></section>}
        </>
      )}
    </div>
  );
}

function Artefacts({ e, attempt }: { e: any; attempt: any }) {
  const P = useProject();
  const { toast } = useApp();
  const tpl = useAsync(() => api.get<any>(`/api/templates`), []);
  const mine = P.objects.filter((o) => o.type_key === "artefact" && o.attributes.exercise_key === e.key);
  const [open, setOpen] = useState<string | null>(null);
  return (
    <section className="col gap">
      <h3>Artefacts for this exercise</h3>
      <div className="row gap wrap">
        {e.artefacts.map((t: string) => (
          <button key={t} className="btn btn-sm" disabled={!attempt || attempt.status !== "in_progress"} onClick={async () => {
            try { const o = await api.post<any>(`/api/projects/${P.project.id}/artefacts`, { template: t, title: tpl.data?.labels?.[t] || t, exercise_key: e.key }); await P.reload(); setOpen(o.id || o.object?.id); }
            catch (er: any) { toast(er.message, "error"); }
          }}>New {tpl.data?.labels?.[t] || t}</button>))}
      </div>
      {mine.map((o) => <ArtefactEditor key={o.id} id={o.id} open={open === o.id} onToggle={() => setOpen(open === o.id ? null : o.id)} />)}
    </section>
  );
}

function ArtefactEditor({ id, open, onToggle }: { id: string; open: boolean; onToggle: () => void }) {
  const P = useProject();
  const { toast } = useApp();
  const o = P.byId.get(id)!;
  const [body, setBody] = useState<string>(o.attributes.body ?? "");
  const [structured, setStructured] = useState<string>(o.attributes.structured ? JSON.stringify(o.attributes.structured, null, 2) : "");
  const [checks, setChecks] = useState<any[] | null>(null);
  const isText = o.attributes.body !== undefined;
  const [review, setReview] = useState<string>(o.attributes.review_date ?? "");
  const [mode, setMode] = useState<"edit" | "read" | "source">("edit");
  let parsed: any = null; try { parsed = structured ? JSON.parse(structured) : null; } catch { /* shown on save */ }
  const setParsed = (v: any) => setStructured(JSON.stringify(v, null, 2));
  const validate = async () => { try { setChecks((await api.get<any>(`/api/artefacts/${id}/validate`)).checks); } catch (er: any) { toast(er.message, "error"); } };
  const save = async () => {
    try {
      let attrs: any;
      if (isText) attrs = { body };
      else { try { attrs = { structured: JSON.parse(structured) }; } catch (er: any) { toast(`Not valid JSON: ${er.message}`, "error"); return; } }
      if (review !== (o.attributes.review_date ?? "")) attrs.review_date = review || null;
      await P.patchObject(o, { attributes: attrs }, "Artefact edit");
      toast(`Saved ${o.stable_id}`); validate();
    } catch (er: any) { toast(er.message, "error"); }
  };
  return (
    <div className="card">
      <button className="row gap linkish block" onClick={onToggle} aria-expanded={open}><Id>{o.stable_id}</Id><b>{o.title}</b>&nbsp;<span className="muted small">{String(o.attributes.template).replace(/_/g, " ")} · revision {o.revision_no}</span></button>
      {open && (
        <div className="col gap mt">
          <div className="row gap"><div className="tabs inline">{([["edit", "Edit"], ...(isText ? [["read", "Preview"]] : [["source", "Source"]])] as [any, string][]).map(([k, l]) => <button key={k} className={`tab ${mode === k ? "active" : ""}`} aria-pressed={mode === k} onClick={() => setMode(k)}>{l}</button>)}</div>
            <span className="grow" /><label className="small">Review on <input type="date" value={review} onChange={(x) => setReview(x.target.value)} /></label></div>
          {isText && mode === "read" ? <TextPreview body={body} /> : !isText && mode === "edit" && parsed?.columns ? <TableEditor value={parsed} onChange={setParsed} />
            : !isText && mode === "edit" && parsed?.tree ? <TreeEditor value={parsed} onChange={setParsed} />
            : isText ? <textarea rows={14} className="code-edit" value={body} onChange={(x) => setBody(x.target.value)} aria-label="Artefact text" />
            : <textarea rows={14} className="code-edit" value={structured} onChange={(x) => setStructured(x.target.value)} aria-label="Artefact table" spellCheck={false} />}
          <div className="row gap"><button className="btn btn-primary btn-sm" onClick={save}>Save and validate</button><button className="btn btn-sm" onClick={validate}>Validate</button>
            <span className="muted small">Cite sources as SRC-001 §2. Dates as YYYY-MM-DD. Names and contact details are flagged.</span></div>
          {checks && <Checks checks={checks} />}
        </div>
      )}
    </div>
  );
}

// ---------------------------------------------------------------- skills and evidence

function Skills() {
  const P = useProject();
  const { data, error } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/skills`), [P.project.id, P.version]);
  if (error) return <div className="pad"><ErrorBox error={error} /></div>;
  if (!data) return <div className="pad"><Loading /></div>;
  const idx = (s: string) => data.states.indexOf(s);
  return (
    <div className="pad col gap">
      <p className="small">{data.note}</p>
      <table className="grid">
        <thead><tr><th>Competency</th><th>Technical work</th><th>Adoption with people</th><th>Exercises, evidence and next step</th></tr></thead>
        <tbody>{data.competencies.map((c: any) => (
          <tr key={c.key}><td>{c.label}{!c.core && <span className="muted small"> (additional)</span>}</td>
            <td><div className="state-bar" title={c.technical_state}>{data.states.slice(1).map((s: string, i: number) => <span key={s} className={i < idx(c.technical_state) ? "on" : ""} />)}</div><span className="small">{c.technical_state.replace(/_/g, " ")}</span></td>
            <td><span className="small">{c.adoption_state.replace(/_/g, " ")}</span></td>
            <td className="small">{c.exercises.map((x: any) => <div key={x.exercise} className="skill-row"><button className="linkish" onClick={() => P.setView("practice", { tab: "exercises", ex: x.exercise })}>{x.title}</button> <span className={`pill ${x.state === "unattempted" ? "" : "pill-ok"}`}>{x.state.replace(/_/g, " ")}</span>
              {x.artefacts?.length > 0 && <span className="muted"> {x.artefacts.map((t: any) => t.stable_id || t).join(", ")}</span>}<div className="muted">{x.state === "unattempted" ? "" : `Verified by ${x.verification}. `}{x.gaps?.length ? `${x.gaps.length} check${x.gaps.length === 1 ? "" : "s"} open. ` : ""}Next: {x.next}</div></div>)}</td></tr>))}</tbody>
      </table>
      <p className="muted small">{data.disclaimer}</p>
    </div>
  );
}

// ---------------------------------------------------------------- onboarding

const ONBOARDING_TASKS = ["Find the current policy", "Submit a correction", "Schedule a review", "Follow-up: do a maintenance check later"];

function Onboarding({ embedded = false }: { embedded?: boolean }) {
  const P = useProject();
  const { toast } = useApp();
  const list = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/onboarding`), [P.project.id]);
  const [f, setF] = useState({ mode: "solo_simulation", consent: false, participant_code: "", duration_min: 30, completed: true, errors: 0, questions: "", assistance: "" });
  const [tasks, setTasks] = useState(ONBOARDING_TASKS.map((t) => ({ task: t, result: "", minutes: "" })));
  const save = async () => {
    try {
      await api.post(`/api/projects/${P.project.id}/onboarding`, { ...f, tasks: tasks.filter((t) => t.result).map((t) => ({ ...t, minutes: Number(t.minutes) || null })), duration_s: f.duration_min * 60, questions: f.questions.split("\n").filter(Boolean), assistance: f.assistance.split("\n").filter(Boolean) });
      toast("Session recorded"); list.reload();
    } catch (e: any) { toast(e.message, "error"); }
  };
  return (
    <div className={embedded ? "col gap" : "pad col gap"}>
      {embedded && <h3>Onboarding session</h3>}
      <p className="small">Record a contributor onboarding session. A solo simulation is you playing the newcomer. An observed session needs the participant's consent and an anonymous code (P-01), never a name. Nothing is invented: only what you enter is stored.</p>
      <div className="form-grid">
        <label>Mode<select value={f.mode} onChange={(e) => setF({ ...f, mode: e.target.value })}><option value="solo_simulation">Solo simulation</option><option value="observed">Observed, with consent</option></select></label>
        {f.mode === "observed" && <><label>Participant code<input placeholder="P-01" value={f.participant_code} onChange={(e) => setF({ ...f, participant_code: e.target.value.toUpperCase() })} /></label>
          <label className="row gap"><input type="checkbox" checked={f.consent} onChange={(e) => setF({ ...f, consent: e.target.checked })} /> Consent recorded</label></>}
        <label>Minutes<input type="number" min={1} value={f.duration_min} onChange={(e) => setF({ ...f, duration_min: Number(e.target.value) })} /></label>
        <label>Errors<input type="number" min={0} value={f.errors} onChange={(e) => setF({ ...f, errors: Number(e.target.value) })} /></label>
        <label className="row gap"><input type="checkbox" checked={f.completed} onChange={(e) => setF({ ...f, completed: e.target.checked })} /> Completed the task</label>
      </div>
      <table className="grid"><thead><tr><th>Task, using only the guide</th><th>Result</th><th>Minutes</th></tr></thead>
        <tbody>{tasks.map((t, i) => <tr key={t.task}><td>{t.task}</td>
          <td><select value={t.result} aria-label={`Result: ${t.task}`} onChange={(e) => setTasks(tasks.map((x, k) => (k === i ? { ...x, result: e.target.value } : x)))}><option value="">Not done</option><option value="alone">Done alone</option><option value="with help">Done with help</option><option value="failed">Tried, not finished</option></select></td>
          <td><input className="w-num" type="number" min={0} value={t.minutes} aria-label={`Minutes: ${t.task}`} onChange={(e) => setTasks(tasks.map((x, k) => (k === i ? { ...x, minutes: e.target.value } : x)))} /></td></tr>)}</tbody></table>
      <textarea rows={3} placeholder="Questions they asked (one per line)" value={f.questions} onChange={(e) => setF({ ...f, questions: e.target.value })} />
      <textarea rows={2} placeholder="Help they needed (one per line)" value={f.assistance} onChange={(e) => setF({ ...f, assistance: e.target.value })} />
      <div><button className="btn btn-primary" onClick={save}>Record session</button></div>
      <h3>Sessions</h3>
      {!list.data?.sessions?.length ? <p className="muted small">None recorded.</p> : (
        <table className="grid"><thead><tr><th>When</th><th>Mode</th><th>Participant</th><th>Minutes</th><th>Completed</th><th>Errors</th><th>Tasks</th></tr></thead>
          <tbody>{list.data.sessions.map((s: any) => <tr key={s.id}><td className="small">{ago(s.started_at)}</td><td>{s.mode.replace("_", " ")}</td><td>{s.participant_code}</td><td>{s.duration_s ? Math.round(s.duration_s / 60) : ""}</td><td>{s.completed ? "yes" : "no"}</td><td>{s.errors}</td><td className="small">{(s.tasks || []).map((t: any) => <div key={t.task}>{t.task}: {t.result}</div>)}</td></tr>)}</tbody></table>
      )}
    </div>
  );
}

// ---------------------------------------------------------------- case-study export

function CaseStudy() {
  const P = useProject();
  const { toast } = useApp();
  const [redact, setRedact] = useState(true);
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/case-study?redact=${redact}`), [P.project.id, redact]);
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading label="Composing the case study" /></div>;
  return (
    <div className="pad col gap">
      <p className="small">A private draft for your portfolio: vocabulary, decisions, evaluation results and your rationales, from the records. Publication stays with you; nothing is sent anywhere.</p>
      <div className="row gap wrap">
        <label className="row gap small"><input type="checkbox" checked={redact} onChange={(e) => setRedact(e.target.checked)} /> Redact names, emails and phone numbers</label>
        <span className={`pill ${data.redaction_findings.length ? "pill-warn" : "pill-ok"}`}>{data.redaction_findings.length} finding{data.redaction_findings.length === 1 ? "" : "s"}{redact && data.redaction_findings.length ? " redacted" : ""}</span>
        <span className="grow" />
        <button className="btn btn-sm" onClick={() => download("case-study.md", data.markdown, "text/markdown")}>Download Markdown</button>
        <button className="btn btn-sm" onClick={() => download("case-study.json", JSON.stringify(data.json, null, 2), "application/json")}>Download JSON</button>
      </div>
      {data.redaction_findings.length > 0 && <ul className="small">{data.redaction_findings.map((f: any, i: number) => <li key={i}>{f.kind || f.type}: {f.text || f.match} {f.where ? <span className="muted">in {f.where}</span> : null}</li>)}</ul>}
      {data.note && <p className="muted small">{data.note}</p>}
      <pre className="code preview-md">{data.markdown}</pre>
    </div>
  );
}

function Scale() {
  const { toast } = useApp();
  const [n, setN] = useState(1000);
  const [r, setR] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  return (
    <div className="pad col gap">
      <p className="small">Generates a separate synthetic workspace (example-scale) with many sources and passages, then times retrieval and search on this machine. It tells you how the deterministic retriever behaves at size; it says nothing about a real organisation.</p>
      <div className="row gap"><label className="small">Sources <input type="number" min={10} max={5000} step={100} value={n} onChange={(e) => setN(Number(e.target.value))} /></label>
        <button className="btn btn-primary" disabled={busy} onClick={async () => { setBusy(true); try { setR(await api.post(`/api/lab/scale-test`, { sources: n, passages_per: 3, queries: 20 })); } catch (e: any) { toast(e.message, "error"); } setBusy(false); }}>{busy ? "Generating and timing…" : "Run scale test"}</button></div>
      {r && <div className="card small"><b>{r.label}</b><div>{r.sources} sources · {r.passages} passages · {r.queries} queries · generated in {r.generate_s}s</div>
        <div>Retrieval p50 {r.retrieval_ms.p50} ms · p95 {r.retrieval_ms.p95} ms · max {r.retrieval_ms.max} ms</div><div>Search p50 {r.search_ms.p50} ms · p95 {r.search_ms.p95} ms</div></div>}
    </div>
  );
}
