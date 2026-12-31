// The working parts of the exercises: editors for tables and menus, the tree test, and the agent-interface check.
import React, { useMemo, useRef, useState } from "react";
import { api } from "./api";
import { useProject } from "./Project";
import { Id, useApp, useAsync } from "./util";

// ---------------------------------------------------------------- table artefacts (access matrix, data dictionary, fit-gap)

const CHOICES: Record<string, string[]> = {
  evidence_type: ["documented", "tested", "assumption"], severity: ["low", "medium", "high"], kind: ["person", "service"], required: ["yes", "no"],
};
const nice = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());

export function TableEditor({ value, onChange }: { value: any; onChange: (v: any) => void }) {
  const cols: string[] = value.columns || [];
  const rows: any[] = value.rows || [];
  const set = (i: number, c: string, v: string) => onChange({ ...value, rows: rows.map((r, k) => (k === i ? { ...r, [c]: v } : r)) });
  return (
    <div className="col gap">
      <div className="table-wrap">
        <table className="grid edit-table">
          <thead><tr>{cols.map((c) => <th key={c}>{nice(c)}</th>)}<th><span className="sr-only">Remove</span></th></tr></thead>
          <tbody>{rows.map((r, i) => (
            <tr key={i}>{cols.map((c) => (
              <td key={c}>{CHOICES[c] ? (
                <select value={r[c] || ""} onChange={(e) => set(i, c, e.target.value)} aria-label={`${nice(c)}, row ${i + 1}`}>
                  <option value="">Choose…</option>{[...new Set([...CHOICES[c], ...(r[c] ? [r[c]] : [])])].map((o) => <option key={o}>{o}</option>)}</select>
              ) : <textarea rows={2} value={r[c] ?? ""} onChange={(e) => set(i, c, e.target.value)} aria-label={`${nice(c)}, row ${i + 1}`} />}</td>))}
              <td><button className="btn btn-sm btn-ghost" onClick={() => onChange({ ...value, rows: rows.filter((_, k) => k !== i) })} aria-label={`Remove row ${i + 1}`}>×</button></td></tr>))}</tbody>
        </table>
      </div>
      <div><button className="btn btn-sm" onClick={() => onChange({ ...value, rows: [...rows, Object.fromEntries(cols.map((c) => [c, ""]))] })}>Add row</button>
        {!rows.length && <span className="muted small"> No rows yet.</span>}</div>
    </div>
  );
}

// ---------------------------------------------------------------- navigation tree artefact

type TNode = { label: string; target?: string; children?: TNode[] };

export function TreeEditor({ value, onChange }: { value: any; onChange: (v: any) => void }) {
  const P = useProject();
  const sources = P.objects.filter((o) => o.type_key === "source");
  const edit = (path: number[], fn: (list: TNode[], i: number) => TNode[]) => {
    const go = (list: TNode[], p: number[]): TNode[] => (p.length === 1 ? fn(list, p[0]) : list.map((n, i) => (i === p[0] ? { ...n, children: go(n.children || [], p.slice(1)) } : n)));
    onChange({ ...value, tree: go(value.tree || [], path) });
  };
  const patch = (path: number[], ch: Partial<TNode>) => edit(path, (l, i) => l.map((n, k) => (k === i ? { ...n, ...ch } : n)));
  const move = (path: number[], d: number) => edit(path, (l, i) => { const j = i + d; if (j < 0 || j >= l.length) return l; const c = [...l]; [c[i], c[j]] = [c[j], c[i]]; return c; });
  const row = (n: TNode, path: number[]): React.ReactNode => (
    <li key={path.join(".")}>
      <div className="row gap tree-row">
        <input value={n.label} onChange={(e) => patch(path, { label: e.target.value })} aria-label="Menu label" />
        <select value={n.target || ""} onChange={(e) => patch(path, { target: e.target.value || undefined })} aria-label={`Page behind ${n.label}`}>
          <option value="">No page, only a heading</option>{sources.map((s) => <option key={s.id} value={s.stable_id}>{s.stable_id} {s.title.slice(0, 50)}</option>)}</select>
        <button className="btn btn-sm" onClick={() => patch(path, { children: [...(n.children || []), { label: "New item", children: [] }] })}>Add below</button>
        <button className="btn btn-sm btn-ghost" onClick={() => move(path, -1)} aria-label={`Move ${n.label} up`}>↑</button>
        <button className="btn btn-sm btn-ghost" onClick={() => move(path, 1)} aria-label={`Move ${n.label} down`}>↓</button>
        <button className="btn btn-sm btn-ghost" onClick={() => edit(path, (l, i) => l.filter((_, k) => k !== i))} aria-label={`Remove ${n.label}`}>×</button>
      </div>
      {!!n.children?.length && <ul className="tree-edit">{n.children.map((c, i) => row(c, [...path, i]))}</ul>}
    </li>
  );
  return (
    <div className="col gap">
      <ul className="tree-edit root">{(value.tree || []).map((n: TNode, i: number) => row(n, [i]))}</ul>
      <div><button className="btn btn-sm" onClick={() => onChange({ ...value, tree: [...(value.tree || []), { label: "New item", children: [] }] })}>Add top-level item</button></div>
    </div>
  );
}

// ---------------------------------------------------------------- tree test

const GOALS = [
  { goal: "You want to know up to what amount you may approve an emergency repair today.", target: "SRC-001" },
  { goal: "A tenant asks what counts as an urgent repair. Find the page to send them.", target: "SRC-008" },
  { goal: "Finance asks what a framework supplier charges per hour. Find where that is kept.", target: "SRC-007" },
];

export function TreeTest() {
  const P = useProject();
  const { toast } = useApp();
  const trees = P.objects.filter((o) => o.type_key === "artefact" && o.attributes.template === "nav_tree");
  const events = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/lab-events?kind=tree_test`), [P.project.id]);
  const [run, setRun] = useState<any>(null);
  const [path, setPath] = useState<TNode[]>([]);
  const trail = useRef<{ steps: string[]; wrong: number; t0: number }>({ steps: [], wrong: 0, t0: 0 });
  const [done, setDone] = useState<any[]>([]);
  const latest = useMemo(() => {
    const all: any[] = events.data?.events || [];
    return { task: all.find((e) => e.payload.tree === "task")?.payload, department: all.find((e) => e.payload.tree === "department")?.payload };
  }, [events.data]);
  // ART-001 is the seeded original; every other tree is the learner's
  const kind = (o: any) => (o.attributes.learning_record === false ? "department" : "task");
  const begin = (o: any) => { setRun(o); setDone([]); setPath([]); trail.current = { steps: [], wrong: 0, t0: performance.now() }; };
  const holds = (n: TNode, t: string): boolean => n.target === t || (n.children || []).some((c) => holds(c, t));
  const goal = run && GOALS[done.length];
  const finish = async (completed: boolean) => {
    const r = { ...goal, path: trail.current.steps, completed, wrong_turns: trail.current.wrong, seconds: (performance.now() - trail.current.t0) / 1000 };
    const all = [...done, r];
    setDone(all); setPath([]); trail.current = { steps: [], wrong: 0, t0: performance.now() };
    if (all.length === GOALS.length) {
      try { await api.post(`/api/projects/${P.project.id}/lab-events`, { kind: "tree_test", payload: { tree: kind(run), artefact: run.stable_id, goals: all } }); toast("Tree test saved"); events.reload(); }
      catch (e: any) { toast(e.message, "error"); }
      setRun(null);
    }
  };
  const open = (n: TNode) => { trail.current.steps.push(n.label); if (!holds(n, goal.target)) trail.current.wrong += 1; setPath([...path, n]); };
  const back = () => { trail.current.steps.push("(back)"); setPath(path.slice(0, -1)); };
  const here = path[path.length - 1];
  const list: TNode[] = here ? here.children || [] : run?.attributes.structured?.tree || [];
  return (
    <section className="col gap">
      <h3>Tree test</h3>
      <p className="small muted">Three questions, only the menu labels. Click where you would look. The path, wrong turns and time are recorded. Doing both trees yourself is practice: you already know the content, so it is not evidence about real users.</p>
      {!run ? (
        <div className="row gap wrap">{trees.map((o) => <button key={o.id} className="btn btn-sm" onClick={() => begin(o)}>Test {o.stable_id} {o.title}</button>)}
          {trees.every((o) => kind(o) === "department") && <span className="muted small">Create your own navigation tree above to compare it with the original.</span>}</div>
      ) : (
        <div className="card col gap" aria-live="polite">
          <div className="small muted">Question {done.length + 1} of {GOALS.length} · {run.stable_id}</div><b>{goal.goal}</b>
          <div className="small">{["Menu", ...path.map((n) => n.label)].join(" › ")}</div>
          <div className="col gap-sm">{list.map((n, i) => <button key={i} className="btn tree-pick" onClick={() => open(n)}>{n.label}</button>)}
            {!list.length && <span className="muted small">Nothing further down here.</span>}</div>
          <div className="row gap">
            {here?.target && <button className="btn btn-primary btn-sm" onClick={() => { if (here.target === goal.target) finish(true); else { trail.current.steps.push(`(opened ${here.label}: not it)`); trail.current.wrong += 1; toast("That page does not answer it. Keep looking."); back(); } }}>The answer is here</button>}
            {here && <button className="btn btn-sm" onClick={back}>Back</button>}
            <button className="btn btn-sm btn-ghost" onClick={() => finish(false)}>I can't find it</button>
            <span className="grow" /><button className="btn btn-sm btn-ghost" onClick={() => setRun(null)}>Stop without saving</button>
          </div>
        </div>
      )}
      {(latest.task || latest.department) && (
        <div className="table-wrap"><table className="grid"><thead><tr><th>Question</th><th>Original menu</th><th>Your menu</th></tr></thead>
          <tbody>{GOALS.map((g, i) => <tr key={i}><td className="small">{g.goal}</td>{["department", "task"].map((k) => { const r = (latest as any)[k]?.goals?.[i]; return <td key={k} className="small">{r ? <><b>{r.completed ? "found" : "not found"}</b> · {r.wrong_turns} wrong · {r.seconds}s<div className="muted">{r.path.join(" › ")}</div></> : "not run"}</td>; })}</tr>)}
            <tr><td><b>Total</b></td>{["department", "task"].map((k) => { const r = (latest as any)[k]; return <td key={k} className="small">{r ? `${r.completed}/${r.goals.length} found · ${r.wrong_turns} wrong turns · ${r.seconds}s` : "not run"}</td>; })}</tr></tbody></table></div>
      )}
    </section>
  );
}

// ---------------------------------------------------------------- agent interface check (module 12)

export function ParityTest() {
  const P = useProject();
  const { toast } = useApp();
  const last = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/mcp/parity`), [P.project.id]);
  const [busy, setBusy] = useState(false);
  const r = last.data?.parity;
  const go = async () => { setBusy(true); try { await api.post(`/api/projects/${P.project.id}/mcp/parity`); last.reload(); } catch (e: any) { toast(e.message, "error"); } setBusy(false); };
  return (
    <section className="col gap">
      <h3>Agent interface check</h3>
      <p className="small muted">Asks the same questions through the app and through the read-only agent interface (MCP), as three identities. It also tries unknown IDs, and withdraws one permission for the length of the test.</p>
      <div className="row gap"><button className="btn btn-sm btn-primary" onClick={go} disabled={busy}>{busy ? "Checking…" : "Run the check"}</button>
        {r && <span className={`pill ${r.passed ? "pill-ok" : "pill-error"}`}>{r.ok} of {r.total} pass</span>}</div>
      {r && <ul className="checks small">{r.checks.map((c: any, i: number) => <li key={i} className={c.passed ? "ok" : "no"}><span aria-hidden>{c.passed ? "✓" : "✕"}</span> {c.label} <span className="muted">· {c.detail}</span></li>)}</ul>}
    </section>
  );
}

// ---------------------------------------------------------------- plain preview of a text artefact

/** Text with its record IDs as links that open the record beside the text. */
export function Linked({ text }: { text: string }) {
  const P = useProject();
  return <>{text.split(/(\b[A-Z]{2,5}-\d{3,}\b)/).map((t, i) => {
    const o = i % 2 ? P.objects.find((x) => x.stable_id === t) : null;
    return o ? <button key={i} className="linkish id-link" title={o.title} onClick={() => P.select(o.id)}><Id>{t}</Id></button> : t;
  })}</>;
}

export function TextPreview({ body }: { body: string }) {
  return <div className="text-preview">{body.split("\n").map((l, i) => { const h = l.match(/^(#{1,3})\s+(.*)/); return h ? <h4 key={i}>{h[2]}</h4> : l.trim() ? <p key={i}><Linked text={l} /></p> : null; })}</div>;
}
