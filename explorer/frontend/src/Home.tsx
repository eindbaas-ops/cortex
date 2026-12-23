import React, { useState } from "react";
import { api, setActor } from "./api";
import { ago, Empty, ErrorBox, href, Loading, navigate, useApp, useAsync } from "./util";

const KIND_LABEL: Record<string, string> = { research: "Research", venture: "Ventures", client: "Clients", personal: "Personal" };
const FAM_COLOR: Record<string, string> = { business: "#b7791f", engineering: "#3b5bdb", data: "#0f8a7e", research: "#7c4dbe", automation: "#5c6672" };

function MiniMap({ mini }: { mini: { nodes: [number, number, string][]; links: [number, number][] } }) {
  if (!mini.nodes.length) return <div className="mini mini-empty">Empty map</div>;
  const xs = mini.nodes.map((n) => n[0]), ys = mini.nodes.map((n) => n[1]);
  const minX = Math.min(...xs), minY = Math.min(...ys), w = Math.max(...xs) - minX + 200, h = Math.max(...ys) - minY + 80;
  return (
    <svg className="mini" viewBox={`${minX - 40} ${minY - 30} ${w + 80} ${h + 60}`} preserveAspectRatio="xMidYMid meet" aria-hidden>
      {mini.links.map(([a, b], i) => (
        <line key={i} x1={mini.nodes[a][0] + 90} y1={mini.nodes[a][1] + 30} x2={mini.nodes[b][0] + 90} y2={mini.nodes[b][1] + 30}
          stroke="#c9ccd3" strokeWidth={4} />
      ))}
      {mini.nodes.map(([x, y, f], i) => <rect key={i} x={x} y={y} width={180} height={60} rx={10} fill="#fff" stroke={FAM_COLOR[f] || "#888"} strokeWidth={6} />)}
    </svg>
  );
}

export function Home() {
  const { toast, session } = useApp();
  const { data, error, loading, reload } = useAsync(() => api.get<{ workspaces: any[] }>("/api/home"), []);
  const digest = useAsync(() => api.get<any>("/api/home/digest"), []);
  const [creating, setCreating] = useState<string | null>(null);
  const [form, setForm] = useState({ key: "", name: "", purpose: "", next_decision: "" });
  const [capture, setCapture] = useState({ text: "", project: "", type: "question" });
  const [confirmRemove, setConfirmRemove] = useState<string | null>(null);

  if (loading && !data) return <div className="page"><Loading label="Loading projects" /></div>;
  if (error) return <div className="page"><ErrorBox error={error} onRetry={reload} /></div>;
  // Your own work leads. Fictional practice material and examples sit at the bottom, out of the way, unless they
  // are all there is (a fresh install, or practising as a persona).
  const everything = data!.workspaces;
  const realWs = everything.filter((w) => !w.is_example);
  const hasReal = realWs.some((w) => w.projects.length);
  const wss = hasReal ? realWs : everything;
  const practiceWs = hasReal ? everything.filter((w) => w.is_example && w.projects.length) : [];
  const realIds = new Set(wss.flatMap((w) => w.projects.map((p: any) => p.id)));
  const all = wss.flatMap((w) => w.projects.map((p: any) => ({ ...p, workspace: w })));
  const recent = [...all].sort((a, b) => (b.last_seen_at || b.updated_at || "").localeCompare(a.last_seen_at || a.updated_at || ""))[0];

  const create = async (wsId: string) => {
    try {
      const p = await api.post<any>(`/api/workspaces/${wsId}/projects`, form);
      toast(`Created ${p.name}`);
      navigate(href(p.id, "map"));
    } catch (e: any) { toast(e.message, "error"); }
  };
  const doCapture = async () => {
    const pid = capture.project || recent?.id;
    if (!pid || !capture.text.trim()) return;
    try {
      const r = await api.post<any>(`/api/projects/${pid}/objects`, { type_key: capture.type, title: capture.text.trim(), reason: "Quick capture" });
      toast(`Captured ${r.object.stable_id}`);
      setCapture({ ...capture, text: "" });
      reload();
    } catch (e: any) { toast(e.message, "error"); }
  };
  const removeExample = async (wsId: string) => {
    try { await api.del(`/api/workspaces/${wsId}/example`); toast("Example workspace removed"); setConfirmRemove(null); reload(); }
    catch (e: any) { toast(e.message, "error"); }
  };

  return (
    <div className="page home">
      <section className="home-head">
        <div>
          <h1>Good to see you.</h1>
          {recent ? (
            <p className="lede">Pick up where you left off in <b>{recent.name}</b>{recent.last_change ? <> · last change: {recent.last_change}</> : null}.</p>
          ) : <p className="lede">Create a project to start mapping.</p>}
        </div>
        {recent && (
          <a className="btn btn-primary btn-lg" href={href(recent.id, recent.last_view || "map", { sel: recent.selected_id })}>
            Resume {recent.key} →
          </a>
        )}
      </section>

      <section className="capture" aria-label="Quick capture">
        <input value={capture.text} placeholder="Capture an idea, question or requirement…" onChange={(e) => setCapture({ ...capture, text: e.target.value })}
          onKeyDown={(e) => e.key === "Enter" && doCapture()} />
        <select value={capture.type} onChange={(e) => setCapture({ ...capture, type: e.target.value })} aria-label="Type">
          <option value="question">Question</option><option value="requirement">Requirement</option>
          <option value="decision">Decision</option><option value="story">Story</option>
        </select>
        <select value={capture.project || recent?.id || ""} onChange={(e) => setCapture({ ...capture, project: e.target.value })} aria-label="Project">
          {all.map((p) => <option key={p.id} value={p.id}>{p.key} · {p.name}</option>)}
        </select>
        <button className="btn" onClick={doCapture} disabled={!capture.text.trim() || !all.length}>Capture</button>
      </section>

      {session.owner && !session.practising && session.writing && <WritingStrip />}

      {digest.data && <Digest d={hasReal ? { ...digest.data, practice: null,
        reviews: digest.data.reviews.filter((r: any) => realIds.has(r.project_id)),
        decisions: digest.data.decisions.filter((r: any) => realIds.has(r.project_id)),
        affected: digest.data.affected.filter((r: any) => realIds.has(r.project_id)) } : digest.data} />}

      {wss.filter((ws) => ws.projects.length || creating === ws.id).map((ws) => (
        <section key={ws.id} className="space">
          <div className="space-head">
            <h2>{ws.name} <span className="muted small">{KIND_LABEL[ws.kind]}{ws.is_example ? " · example data, removable" : ""}</span></h2>
            <div className="row gap">
              {ws.is_example && ws.role === "owner" && (confirmRemove === ws.id
                ? <><span className="small">Delete this example workspace and everything in it?</span>
                    <button className="btn btn-danger btn-sm" onClick={() => removeExample(ws.id)}>Delete</button>
                    <button className="btn btn-sm" onClick={() => setConfirmRemove(null)}>Keep</button></>
                : <button className="btn btn-ghost btn-sm" onClick={() => setConfirmRemove(ws.id)}>Remove example…</button>)}
              {ws.role !== "viewer" && <button className="btn btn-sm" onClick={() => { setCreating(ws.id); setForm({ key: "", name: "", purpose: "", next_decision: "" }); }}>New project</button>}
            </div>
          </div>
          {creating === ws.id && (
            <form className="new-project" onSubmit={(e) => { e.preventDefault(); create(ws.id); }}>
              <input required placeholder="Key (e.g. ATLAS)" value={form.key} maxLength={12} onChange={(e) => setForm({ ...form, key: e.target.value.toUpperCase() })} />
              <input required placeholder="Name" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} />
              <input placeholder="Purpose: what are you trying to achieve?" value={form.purpose} onChange={(e) => setForm({ ...form, purpose: e.target.value })} />
              <input placeholder="Next decision" value={form.next_decision} onChange={(e) => setForm({ ...form, next_decision: e.target.value })} />
              <button className="btn btn-primary" type="submit">Create</button>
              <button className="btn" type="button" onClick={() => setCreating(null)}>Cancel</button>
            </form>
          )}
          <div className="tiles">
            {ws.projects.map((p: any) => (
              <a key={p.id} className="tile" href={href(p.id, p.last_view || "map", { sel: p.selected_id })}>
                <MiniMap mini={p.mini} />
                <div className="tile-body">
                  <div className="tile-title"><span className="key">{p.key}</span> {p.name}</div>
                  <div className="tile-purpose">{p.purpose || <span className="muted">No purpose written yet.</span>}</div>
                  <div className="tile-meta">
                    <div><span className="muted">Last change</span> {p.last_change || "none"} <span className="muted">· {ago(p.last_change_at)}</span></div>
                    {p.next_decision && <div><span className="muted">Next decision</span> {p.next_decision}</div>}
                  </div>
                </div>
              </a>
            ))}
          </div>
        </section>
      ))}
      {practiceWs.length > 0 && <PracticeShelf wss={practiceWs} practice={digest.data?.practice} />}
      {wss.some((ws) => !ws.projects.length && creating !== ws.id) && (
        <section className="space empty-spaces">
          <span className="muted small">Empty spaces:</span>
          {wss.filter((ws) => !ws.projects.length && creating !== ws.id).map((ws) => (
            <span key={ws.id} className="row gap small"><b>{ws.name}</b>
              {ws.role !== "viewer" && <button className="btn btn-sm btn-ghost" onClick={() => { setCreating(ws.id); setForm({ key: "", name: "", purpose: "", next_decision: "" }); }}>New project</button>}</span>
          ))}
        </section>
      )}
    </div>
  );
}

function WritingStrip() {
  const w = useAsync(() => api.get<any>("/api/writing").catch(() => null), []);
  const d = w.data;
  if (!d || !d.connected) return null;
  const order = ["Drafting", "In review", "Approved", "Awaiting confirmation", "Live", "Revised"];
  const latest = d.pieces[0];
  return (
    <section className="digest" aria-label="Writing">
      <a className="digest-card" href="#/writing">
        <h3>Writing</h3>
        <div className="small">{order.filter((s) => d.counts[s]).map((s) => `${d.counts[s]} ${s.toLowerCase()}`).join(" · ") || "No pieces yet"}</div>
        {latest && <div className="small muted">Latest: <b>{latest.title}</b> · {latest.stage} · {ago(latest.updated_at)}</div>}
      </a>
    </section>
  );
}

function PracticeShelf({ wss, practice }: { wss: any[]; practice: any }) {
  const { session } = useApp();
  const personas = session.users.filter((u) => u.simulated);
  return (
    <details className="space practice-shelf">
      <summary><b>Practice and examples</b> <span className="muted small">fictional data for learning the Explorer; your work never mixes with it</span></summary>
      {practice?.exercise && (
        <a className="digest-card practice" href={href(practice.project_id, "practice", { ex: practice.exercise.key })}>
          <h3>Continue practice</h3>
          <div><span className="pill pill-soft">Module {practice.exercise.module}</span> <b>{practice.exercise.title}</b></div>
          <div className="small">{practice.done} of {practice.total} exercises submitted</div>
        </a>
      )}
      {session.owner && personas.length > 0 && (
        <label className="small row gap">Practise as a persona
          <select value="" onChange={(e) => { if (e.target.value) { setActor(e.target.value); window.location.hash = "#/"; window.location.reload(); } }}>
            <option value="">choose…</option>{personas.map((u) => <option key={u.handle} value={u.handle}>{u.display_name}</option>)}
          </select></label>
      )}
      {wss.map((ws) => (
        <div key={ws.id}>
          <h3 className="small">{ws.name} <span className="muted">example data, removable</span></h3>
          <div className="tiles">
            {ws.projects.map((p: any) => (
              <a key={p.id} className="tile" href={href(p.id, p.last_view || "map")}>
                <div className="tile-body"><div className="tile-title"><span className="key">{p.key}</span> {p.name}</div>
                  <div className="tile-purpose">{p.purpose}</div></div>
              </a>
            ))}
          </div>
        </div>
      ))}
    </details>
  );
}

function Digest({ d }: { d: any }) {
  const p = d.practice;
  const any = p || d.decisions.length || d.reviews.length || d.affected.length;
  if (!any) return null;
  return (
    <section className="digest" aria-label="What needs you">
      {p && p.exercise && (
        <a className="digest-card practice" href={href(p.project_id, "practice", { ex: p.exercise.key })}>
          <h3>Continue practice</h3>
          <div><span className="pill pill-soft">Module {p.exercise.module}</span> <b>{p.exercise.title}</b></div>
          <div className="small muted">{p.exercise.goal}</div>
          <div className="small">{p.done} of {p.total} exercises submitted · {p.exercise.status === "in_progress" ? "in progress" : "next up"}</div>
        </a>
      )}
      {d.reviews.length > 0 && (
        <div className="digest-card">
          <h3>Pending reviews</h3>
          {d.reviews.slice(0, 5).map((r: any, i: number) => <a key={i} className="digest-row small" href={href(r.project_id, r.view, r.sel ? { model: r.sel } : {})}><span className="key">{r.project_key}</span> {r.label}</a>)}
        </div>
      )}
      {d.decisions.length > 0 && (
        <div className="digest-card">
          <h3>Recent decisions</h3>
          {d.decisions.map((x: any) => <a key={x.id} className="digest-row small" href={href(x.project_id, "map", { sel: x.id })}><span className="key">{x.project_key}</span> {x.stable_id} {x.title} <span className="muted">{ago(x.updated_at)}</span></a>)}
        </div>
      )}
      {d.affected.length > 0 && (
        <div className="digest-card">
          <h3>Affected by recent changes</h3>
          {d.affected.map((x: any, i: number) => <a key={i} className="digest-row small" href={href(x.project_id, x.view, { tab: "answers" })}><span className="key">{x.project_key}</span> {x.label}</a>)}
        </div>
      )}
    </section>
  );
}
