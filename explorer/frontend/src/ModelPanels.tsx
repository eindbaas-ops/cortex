// Details (owner, what a model describes, what it depends on) and history (compare two revisions) of one model.
import React, { useMemo, useState } from "react";
import { api } from "./api";
import { useProject } from "./Project";
import { ago, ErrorBox, Id, Loading, TypeTag, useApp, useAsync } from "./util";

function Picker({ options, label, onPick }: { options: { id: string; text: string }[]; label: string; onPick: (id: string) => void }) {
  const [q, setQ] = useState("");
  const hits = q.trim() ? options.filter((o) => o.text.toLowerCase().includes(q.trim().toLowerCase())).slice(0, 8) : [];
  return (
    <div className="picker">
      <input value={q} onChange={(e) => setQ(e.target.value)} placeholder={label} aria-label={label} />
      {q.trim() && (hits.length ? <ul className="plain">{hits.map((h) => <li key={h.id}><button className="linkish" onClick={() => { onPick(h.id); setQ(""); }}>{h.text}</button></li>)}</ul> : <div className="muted small">Nothing in this project matches.</div>)}
    </div>
  );
}

export function ModelDetails({ m, onChanged }: { m: any; onChanged: () => void }) {
  const { toast } = useApp();
  const P = useProject();
  const [owner, setOwner] = useState(m.owner_label || "");
  const [err, setErr] = useState<any>(null);
  const objs = useAsync(() => api.get<any>(`/api/projects/${m.project_id}/graph`), [m.project_id]);
  const models = useAsync(() => api.get<any>(`/api/projects/${m.project_id}/models`), [m.project_id]);
  const run = async (f: () => Promise<any>, done: string) => { setErr(null); try { await f(); toast(done); onChanged(); } catch (e: any) { setErr(e); } };
  const link = (type_key: string, target_id: string) => run(() => api.post("/api/links", { type_key, source_id: m.id, target_id, reason: "Linked from the model" }), "Linked");
  const unlink = (l: any) => run(() => api.del(`/api/links/${l.id}?reason=${encodeURIComponent("Removed from the model")}`), "Link removed. It stays in the history.");
  const taken = new Set([m.id, ...m.describes.map((d: any) => d.other_id), ...m.dependencies.map((d: any) => d.other_id)]);
  const describable = useMemo(() => (objs.data?.objects || []).filter((o: any) => o.type_key !== "library_model" && !taken.has(o.id)).map((o: any) => ({ id: o.id, text: `${o.stable_id} ${o.title}` })), [objs.data, m]); // eslint-disable-line react-hooks/exhaustive-deps
  const others = (models.data?.models || []).filter((x: any) => !taken.has(x.id)).map((x: any) => ({ id: x.id, text: `${x.stable_id} ${x.title}` }));
  const reqs = m.describes.filter((d: any) => d.other_type === "requirement"), rest = m.describes.filter((d: any) => d.other_type !== "requirement");
  const uses = m.dependencies.filter((d: any) => d.direction === "out"), usedBy = m.dependencies.filter((d: any) => d.direction === "in");
  const row = (d: any, extra?: React.ReactNode) => (
    <li key={d.id} className="row gap"><Id>{d.other_stable_id}</Id><button className="linkish ellipsis" onClick={() => (d.other_type === "library_model" ? P.setView("models", { model: d.other_id }) : P.select(d.other_id))}>{d.other_title}</button>{extra}
      <span className="grow" />{m.can_edit && <button className="icon-btn" aria-label={`Remove the link to ${d.other_stable_id}`} onClick={() => unlink(d)}>×</button>}</li>
  );
  return (
    <div className="model-body pad model-details">
      {err && <ErrorBox error={err} />}
      <section><h3>Owner</h3>
        <div className="row gap"><input value={owner} disabled={!m.can_edit} onChange={(e) => setOwner(e.target.value)} placeholder="Who keeps this model right?" aria-label="Owner" />
          {m.can_edit && <button className="btn btn-sm" disabled={owner === (m.owner_label || "")} onClick={() => run(() => api.patch(`/api/objects/${m.id}`, { expected_version: m.lock_version, owner_label: owner, reason: "Owner of the model" }), "Owner saved")}>Save</button>}</div>
      </section>
      <section><h3>Requirements it covers</h3>
        {reqs.length ? <ul className="plain">{reqs.map((d: any) => row(d))}</ul> : <p className="muted small">None linked.</p>}
        <h3>Other records it describes</h3>
        {rest.length ? <ul className="plain">{rest.map((d: any) => row(d, <TypeTag type={d.other_type} />))}</ul> : <p className="muted small">None linked.</p>}
        {m.can_edit && <Picker options={describable} label="Link a requirement or record…" onPick={(id) => link("models", id)} />}
      </section>
      <section><h3>Depends on</h3>
        {uses.length ? <ul className="plain">{uses.map((d: any) => row(d, <>{<span className="pill">{d.model_status} · r{d.revision_no}</span>}{d.changed_since && <span className="pill pill-warn">changed after this model</span>}</>))}</ul> : <p className="muted small">No other model.</p>}
        {m.can_edit && <Picker options={others} label="Add a model it depends on…" onPick={(id) => link("model_depends_on", id)} />}
        {usedBy.length > 0 && <><h3>Used by</h3><ul className="plain">{usedBy.map((d: any) => row(d))}</ul></>}
      </section>
      <section><h3>Origin</h3><p className="small">{m.attributes.provenance}</p>
        {m.source_refs?.map((r: any, i: number) => <p key={i} className="small muted">{r.note}: {r.external_id} <code>{r.version}</code></p>)}
        <p className="small muted">Content fingerprint <code>{m.content_sha256.slice(0, 16)}</code></p></section>
    </div>
  );
}

export function ModelHistory({ m }: { m: any }) {
  const revs: any[] = m.revisions || [];
  const approved = m.approvals?.[0]?.revision_no;
  const latest = m.revision_no;
  const [a, setA] = useState<number>(approved && approved !== latest ? approved : revs[1]?.revision_no ?? latest);
  const [b, setB] = useState<number>(latest);
  const d = useAsync(() => (a === b ? Promise.resolve(null) : api.get<any>(`/api/models/${m.id}/diff?a=${a}&b=${b}`)), [m.id, a, b]);
  const opt = (r: any) => <option key={r.revision_no} value={r.revision_no}>revision {r.revision_no}{(m.approvals || []).some((x: any) => x.revision_no === r.revision_no) ? " (approved)" : ""}</option>;
  const s = d.data?.structure;
  return (
    <div className="model-body pad model-details">
      <section><h3>Revisions</h3>
        <ul className="plain">{revs.map((r) => <li key={r.revision_no} className="small"><b>r{r.revision_no}</b> {r.reason || "No reason given"} <span className="muted">· {r.actor} · {ago(r.created_at)}</span>
          {(m.approvals || []).filter((x: any) => x.revision_no === r.revision_no).map((x: any) => <span key="a" className="pill pill-ok">approved</span>)}</li>)}</ul></section>
      {revs.length > 1 && <section><h3>Compare</h3>
        <div className="row gap wrap"><select value={a} onChange={(e) => setA(+e.target.value)} aria-label="From revision">{revs.map(opt)}</select><span>with</span><select value={b} onChange={(e) => setB(+e.target.value)} aria-label="To revision">{revs.map(opt)}</select></div>
        {d.error ? <ErrorBox error={d.error} /> : a === b ? <p className="muted small">Choose two different revisions.</p> : !d.data ? <Loading /> : d.data.same_content ? <p>Same content. Only the title, owner or provenance differs.</p> : (
          <>
            {s.total === 0 && <p>The structure is the same. Only the source text differs.</p>}
            <ul className="plain diff">
              {s.nodes_added.map((n: any) => <li key={`a${n.id}`} className="add">Added {n.label} <span className="muted small">{n.kind}</span></li>)}
              {s.nodes_removed.map((n: any) => <li key={`r${n.id}`} className="del">Removed {n.label} <span className="muted small">{n.kind}</span></li>)}
              {s.nodes_changed.map((n: any) => <li key={`c${n.id}`}>Changed {n.label}: <span className="small">{n.changes.join("; ")}</span></li>)}
              {s.edges_added.map((e: any, i: number) => <li key={`ea${i}`} className="add">Connected {e.from} → {e.to} <span className="muted small">{e.label}</span></li>)}
              {s.edges_removed.map((e: any, i: number) => <li key={`er${i}`} className="del">Disconnected {e.from} → {e.to} <span className="muted small">{e.label}</span></li>)}
            </ul>
            {d.data.source_diff && <details><summary>Source, line by line</summary><pre className="code">{d.data.source_diff}</pre></details>}
          </>)}
      </section>}
    </div>
  );
}
