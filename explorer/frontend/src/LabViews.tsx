// Context lab views: vocabulary, sources and ingestion, governance, retrieval and evaluation. All data comes from the API;
// the server filters by the acting identity, so a restricted record never reaches this code for someone who may not read it.
import React, { useEffect, useMemo, useState } from "react";
import { api } from "./api";
import { useProject } from "./Project";
import { ago, Empty, ErrorBox, Id, Loading, useApp, useAsync } from "./util";

const LIFECYCLES = ["draft", "reviewed", "approved", "superseded", "archived"];
const AUTHORITY = ["authoritative", "reference", "unknown", "informal", "duplicate", "superseded"];

function Tabs({ tabs, value, onChange }: { tabs: [string, string][]; value: string; onChange: (k: string) => void }) {
  return (
    <div className="tabs inline" role="tablist">
      {tabs.map(([k, l]) => <button key={k} role="tab" aria-selected={k === value} className={`tab ${k === value ? "active" : ""}`} onClick={() => onChange(k)}>{l}</button>)}
    </div>
  );
}

function useTab(key: string, def: string): [string, (k: string) => void] {
  const P = useProject();
  const v = P.params.get(key) || def;
  return [v, (k: string) => P.setView(P.view, { [key]: k })];
}

function lab(o: any) { return `${o.stable_id} ${o.title}`; }

// ---------------------------------------------------------------- vocabulary

export function VocabularyView() {
  const P = useProject();
  const { toast } = useApp();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/vocabulary`), [P.project.id, P.version]);
  const [q, setQ] = useState("");
  const [sel, setSel] = useState<string | null>(P.params.get("concept"));
  const [newLabel, setNewLabel] = useState({ label: "", lang: "nl", kind: "synonym" });
  const [mergeInto, setMergeInto] = useState("");
  const [preview, setPreview] = useState<any>(null);
  const [linkTo, setLinkTo] = useState({ type: "broader", target: "" });
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading label="Loading vocabulary" /></div>;
  const cs: any[] = data.concepts;
  const byId = new Map(cs.map((c) => [c.id, c]));
  const bySid = new Map(cs.map((c) => [c.stable_id, c]));
  const shown = cs.filter((c) => !q || (c.stable_id + " " + c.title + " " + c.labels.map((l: any) => l.label).join(" ")).toLowerCase().includes(q.toLowerCase()));
  const facets = [...new Set(shown.map((c) => c.attributes.facet || "general"))].sort();
  const c = sel ? byId.get(sel) : null;
  const iss = data.issues;
  const canWrite = P.project.role !== "viewer";
  const refresh = async () => { await P.reload(); reload(); };
  const addLabel = async () => {
    if (!c || !newLabel.label.trim()) return;
    try { await api.post(`/api/concepts/${c.id}/labels`, { ...newLabel, expected_version: c.lock_version }); toast(`Added “${newLabel.label}” to ${c.stable_id}`); setNewLabel({ ...newLabel, label: "" }); refresh(); }
    catch (e: any) { toast(e.message, "error"); }
  };
  const removeLabel = async (l: any) => {
    try { await api.del(`/api/concepts/${c.id}/labels?${new URLSearchParams({ label: l.label, lang: l.lang, expected_version: String(c.lock_version) })}`); toast(`Removed “${l.label}”`); refresh(); }
    catch (e: any) { toast(e.message, "error"); }
  };
  const linksOf = (type: string) => data.links.filter((l: any) => l.type_key === type && (l.source_id === c?.id || l.target_id === c?.id));
  return (
    <div className="split-view">
      <aside className="split-list" aria-label="Concepts">
        <div className="pad-sm col gap">
          <input placeholder="Filter concepts and labels" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Filter concepts" />
          {iss.total > 0 ? (
            <div className="issues small">
              <b>{iss.total} vocabulary issue{iss.total === 1 ? "" : "s"}</b>
              {iss.cycles.map((cy: string[], i: number) => <button key={i} className="issue" onClick={() => setSel(bySid.get(cy[0])?.id)}>Cycle {cy.join(" → ")}</button>)}
              {iss.ambiguous_labels.map((a: any, i: number) => <button key={i} className="issue" onClick={() => setSel(bySid.get(a.concepts[0])?.id)}>“{a.label}” ({a.lang}) on {a.concepts.join(", ")}</button>)}
              {iss.orphans.map((o: string) => <button key={o} className="issue" onClick={() => setSel(bySid.get(o)?.id)}>Orphan {o}</button>)}
            </div>
          ) : <div className="pill pill-ok">No cycles, ambiguous labels or orphans</div>}
        </div>
        {facets.map((f) => (
          <div key={f}>
            <div className="nav-heading pad-x">{f}</div>
            {shown.filter((x) => (x.attributes.facet || "general") === f).map((x) => (
              <button key={x.id} className={`list-row ${sel === x.id ? "active" : ""}`} onClick={() => setSel(x.id)}>
                <Id>{x.stable_id}</Id> <span className="grow ellipsis">{x.title}</span>
                {x.attributes.redirect_to && <span className="pill">→ {x.attributes.redirect_to}</span>}
              </button>
            ))}
          </div>
        ))}
      </aside>
      <div className="split-main">
        {!c ? <Empty title="Select a concept">Labels in English and Dutch, broader and related concepts, definitions and exclusions. Retrieval expands a question through these labels.</Empty> : (
          <div className="pad col gap">
            <div className="row gap wrap"><Id>{c.stable_id}</Id><h2>{c.title}</h2><span className="pill">{c.attributes.facet}</span>
              {c.attributes.redirect_to && <span className="pill pill-warn">merged into {c.attributes.redirect_to}</span>}
              <span className="muted small">used by {c.usage} record{c.usage === 1 ? "" : "s"}</span></div>
            <p>{c.attributes.definition || <span className="muted">No definition.</span>}</p>
            {(c.attributes.examples?.length > 0 || c.attributes.exclusions?.length > 0) && (
              <div className="two-col small">
                <div><h3>Examples</h3><ul>{(c.attributes.examples || []).map((e: string) => <li key={e}>{e}</li>)}</ul></div>
                <div><h3>Not this</h3><ul>{(c.attributes.exclusions || []).map((e: string) => <li key={e}>{e}</li>)}</ul></div>
              </div>
            )}
            <section>
              <h3>Labels</h3>
              <div className="row gap wrap">
                {c.labels.map((l: any) => (
                  <span key={l.lang + l.label} className={`label-chip ${l.kind}`}>
                    <span className="muted small">{l.lang}</span> {l.label}{l.kind === "preferred" ? " ★" : ""}
                    {canWrite && l.kind !== "preferred" && <button className="icon-btn" aria-label={`Remove ${l.label}`} onClick={() => removeLabel(l)}>×</button>}
                  </span>
                ))}
              </div>
              {canWrite && (
                <div className="row gap wrap mt">
                  <input placeholder="Add a label, e.g. spoedreparatie" value={newLabel.label} onChange={(e) => setNewLabel({ ...newLabel, label: e.target.value })} onKeyDown={(e) => e.key === "Enter" && addLabel()} aria-label="New label" />
                  <select value={newLabel.lang} onChange={(e) => setNewLabel({ ...newLabel, lang: e.target.value })} aria-label="Language"><option value="nl">Dutch</option><option value="en">English</option></select>
                  <select value={newLabel.kind} onChange={(e) => setNewLabel({ ...newLabel, kind: e.target.value })} aria-label="Label kind"><option value="synonym">synonym</option><option value="preferred">preferred</option></select>
                  <button className="btn" onClick={addLabel} disabled={!newLabel.label.trim()}>Add label</button>
                </div>
              )}
            </section>
            <section>
              <h3>Relations</h3>
              {["broader", "related"].map((t) => (
                <div key={t} className="small">
                  {linksOf(t).map((l: any) => {
                    const out = l.source_id === c.id;
                    const other = byId.get(out ? l.target_id : l.source_id);
                    return (
                      <div key={l.id} className="row gap">
                        <span className="muted w-sm">{t === "broader" ? (out ? "broader" : "narrower") : "related"}</span>
                        <button className="linkish" onClick={() => setSel(other?.id)}>{other ? lab(other) : "?"}</button>
                        {l.confidence === "inferred" && <span className="pill pill-warn">inferred</span>}
                        {canWrite && <button className="icon-btn" aria-label="Remove relation" onClick={async () => { await P.deleteLink({ id: l.id, type_key: l.type_key }); reload(); }}>×</button>}
                      </div>
                    );
                  })}
                </div>
              ))}
              {canWrite && (
                <div className="row gap wrap mt">
                  <select value={linkTo.type} onChange={(e) => setLinkTo({ ...linkTo, type: e.target.value })} aria-label="Relation"><option value="broader">has broader</option><option value="related">is related to</option></select>
                  <select value={linkTo.target} onChange={(e) => setLinkTo({ ...linkTo, target: e.target.value })} aria-label="Target concept">
                    <option value="">Choose a concept…</option>{cs.filter((x) => x.id !== c.id).map((x) => <option key={x.id} value={x.id}>{lab(x)}</option>)}
                  </select>
                  <button className="btn" disabled={!linkTo.target} onClick={async () => { await P.createLink(linkTo.type, c.id, linkTo.target, { reason: "Vocabulary edit" }); setLinkTo({ ...linkTo, target: "" }); reload(); }}>Link</button>
                </div>
              )}
            </section>
            {canWrite && !c.attributes.redirect_to && (
              <section>
                <h3>Merge a duplicate into this concept</h3>
                <div className="row gap wrap">
                  <select value={mergeInto} onChange={(e) => { setMergeInto(e.target.value); setPreview(null); }} aria-label="Concept to absorb">
                    <option value="">Concept to absorb…</option>{cs.filter((x) => x.id !== c.id && !x.attributes.redirect_to).map((x) => <option key={x.id} value={x.id}>{lab(x)}</option>)}
                  </select>
                  <button className="btn" disabled={!mergeInto} onClick={async () => { try { setPreview(await api.get(`/api/concepts/merge-preview?survivor=${c.id}&absorbed=${mergeInto}`)); } catch (e: any) { toast(e.message, "error"); } }}>Preview merge</button>
                </div>
                {preview && (
                  <div className="preview small">
                    <p>{preview.absorbed?.stable_id} {preview.absorbed?.title} will redirect to {preview.survivor?.stable_id} {preview.survivor?.title}. Its labels and links move; the concept is retired, not deleted.</p>
                    {preview.labels_moved && <p>Labels moved: {preview.labels_moved.map((l: any) => `${l.label} (${l.lang})`).join(", ") || "none"}</p>}
                    {preview.links_moved !== undefined && <p>Links moved: {Array.isArray(preview.links_moved) ? preview.links_moved.length : preview.links_moved}</p>}
                    <button className="btn btn-primary btn-sm" onClick={async () => {
                      try { await api.post(`/api/concepts/merge`, { survivor_id: c.id, absorbed_id: mergeInto, reason: "Duplicate concept" }); toast("Merged; the absorbed concept now redirects"); setPreview(null); setMergeInto(""); refresh(); }
                      catch (e: any) { toast(e.message, "error"); }
                    }}>Merge and redirect</button>
                  </div>
                )}
              </section>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- sources and ingestion

export function SourcesView() {
  const P = useProject();
  const isLab = P.project.workspace_slug === "example-delta";
  const [tab, setTab] = useTab("tab", "sources");
  return (
    <div className="lab-view">
      <div className="toolbar"><Tabs tabs={[["sources", "Sources"], ["ingestion", isLab ? "Ingestion" : "Connect and sync"]]} value={tab} onChange={setTab} />
        <span className="muted small">{tab === "sources" ? "Metadata decides what retrieval may use: lifecycle, authority, effective dates and access."
          : isLab ? "Fixture connectors, run locally. Nothing external is contacted." : "Reads a repository or folder on this machine. Read-only: nothing there is changed."}</span></div>
      {tab === "sources" ? <SourceList /> : <Ingestion />}
    </div>
  );
}

function SourceList() {
  const P = useProject();
  const { toast } = useApp();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/sources`), [P.project.id, P.version]);
  const [sel, setSel] = useState<string | null>(P.params.get("source"));
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading label="Loading sources" /></div>;
  const ss: any[] = data.sources;
  const s = ss.find((x) => x.id === sel);
  return (
    <div className="split-view">
      <div className="split-list wide table-wrap">
        <table className="grid">
          <thead><tr><th>Source</th><th>System</th><th>Lifecycle</th><th>Authority</th><th>In force</th><th>Access</th><th>Issues</th></tr></thead>
          <tbody>{ss.map((x) => {
            const a = x.attributes;
            return (
              <tr key={x.id} className={`clickable ${sel === x.id ? "selected" : ""}`} onClick={() => setSel(x.id)}>
                <td><Id>{x.stable_id}</Id> {x.title}</td><td className="small">{a.source_system}{a.origin_system ? ` (${a.origin_system})` : ""} · {a.language}</td>
                <td><span className={`pill ${a.lifecycle === "approved" ? "pill-ok" : a.lifecycle === "superseded" || a.lifecycle === "archived" ? "" : "pill-warn"}`}>{a.lifecycle}</span></td>
                <td className="small">{a.authority}</td><td className="small nowrap">{a.effective_from || "?"}<br />→ {a.effective_to || "open"}</td>
                <td>{x.visibility === "restricted" ? <span className="pill pill-error">restricted</span> : <span className="muted small">project</span>}</td>
                <td className="small">{x.issues.length ? <span className="pill pill-warn">{x.issues.length}</span> : ""}{x.duplicate_of ? <span className="pill">copy of {x.duplicate_of}</span> : ""}{x.superseded_by ? <span className="pill">superseded by {x.superseded_by}</span> : ""}</td>
              </tr>
            );
          })}</tbody>
        </table>
      </div>
      <div className="split-main narrow">
        {!s ? <Empty title="Select a source">See its passages, extracted claims, metadata problems and who may read it.</Empty>
          : <SourceDetail key={s.id + s.lock_version} s={s} all={ss} required={data.required_fields} onSaved={async () => { await P.reload(); reload(); }} toast={toast} />}
      </div>
    </div>
  );
}

function SourceDetail({ s, required, onSaved, toast, all }: { s: any; required: string[]; onSaved: () => void; toast: any; all: any[] }) {
  const P = useProject();
  const [rel, setRel] = useState({ type: "supersedes", target: "" });
  const a = s.attributes;
  const [f, setF] = useState({ lifecycle: a.lifecycle, authority: a.authority, effective_from: a.effective_from || "", effective_to: a.effective_to || "", owner: a.owner || "", steward: a.steward || "", review_date: a.review_date || "" });
  const [reason, setReason] = useState("");
  const [trace, setTrace] = useState<any>(null);
  const [grantTo, setGrantTo] = useState("");
  const { session } = useApp();
  const canWrite = P.project.role !== "viewer";
  const dirty = Object.entries(f).some(([k, v]) => (a[k] || "") !== v);
  const save = async () => {
    const attributes: any = {};
    Object.entries(f).forEach(([k, v]) => { if ((a[k] || "") !== v) attributes[k] = v || null; });
    try { await api.patch(`/api/sources/${s.id}`, { expected_version: s.lock_version, attributes, reason }); toast(`Saved ${s.stable_id}: new revision, passages unchanged`); onSaved(); }
    catch (e: any) { toast(e.message, "error"); }
  };
  return (
    <div className="pad col gap">
      <div className="row gap wrap"><Id>{s.stable_id}</Id><h2>{s.title}</h2></div>
      <div className="muted small">{a.doc_type} · {a.source_system} · <code>{a.locator}</code> · revision {s.revision_no}{a.external_revision ? ` · upstream ${a.external_revision}` : ""}{a.fixture ? " · fixture" : ""}</div>
      {s.issues.length > 0 && <div className="banner warn small">{s.issues.map((i: any, n: number) => <div key={n}>{typeof i === "string" ? i : i.message || i.field}</div>)}</div>}
      <section className="form-grid">
        <label>Lifecycle<select disabled={!canWrite} value={f.lifecycle} onChange={(e) => setF({ ...f, lifecycle: e.target.value })}>{LIFECYCLES.map((x) => <option key={x}>{x}</option>)}</select></label>
        <label>Authority<select disabled={!canWrite} value={f.authority} onChange={(e) => setF({ ...f, authority: e.target.value })}>{AUTHORITY.map((x) => <option key={x}>{x}</option>)}</select></label>
        <label>In force from<input disabled={!canWrite} type="date" value={f.effective_from} onChange={(e) => setF({ ...f, effective_from: e.target.value })} /></label>
        <label>In force until<input disabled={!canWrite} type="date" value={f.effective_to} onChange={(e) => setF({ ...f, effective_to: e.target.value })} /></label>
        <label>Owner<input disabled={!canWrite} value={f.owner} onChange={(e) => setF({ ...f, owner: e.target.value })} /></label>
        <label>Steward<input disabled={!canWrite} value={f.steward} onChange={(e) => setF({ ...f, steward: e.target.value })} /></label>
        <label>Review by<input disabled={!canWrite} type="date" value={f.review_date} onChange={(e) => setF({ ...f, review_date: e.target.value })} /></label>
      </section>
      {canWrite && dirty && (
        <div className="row gap"><input className="grow" placeholder="Why? e.g. Replaced by v3 on 2026-09-01" value={reason} onChange={(e) => setReason(e.target.value)} />
          <button className="btn btn-primary" disabled={!reason.trim()} onClick={save}>Save metadata</button></div>
      )}
      <p className="muted small">Required metadata: {required.join(", ")}. Superseding keeps the old version answerable for its own period; deleting would lose that.</p>
      <section>
        <h3>Relations to other sources</h3>
        {P.links.filter((l) => (l.type_key === "supersedes" || l.type_key === "duplicate_of") && (l.source_id === s.id || l.target_id === s.id)).map((l) => {
          const out = l.source_id === s.id; const other = all.find((x) => x.id === (out ? l.target_id : l.source_id));
          return <div key={l.id} className="row gap small"><span className="muted">{l.type_key === "supersedes" ? (out ? "supersedes" : "is superseded by") : (out ? "is a duplicate of" : "has duplicate")}</span>
            <b>{other ? `${other.stable_id} ${other.title}` : "?"}</b>{canWrite && <button className="icon-btn" aria-label="Remove relation" onClick={async () => { await P.deleteLink({ id: l.id, type_key: l.type_key }); onSaved(); }}>×</button>}</div>;
        })}
        {canWrite && (
          <div className="row gap wrap mt">
            <select value={rel.type} onChange={(e) => setRel({ ...rel, type: e.target.value })} aria-label="Relation"><option value="supersedes">supersedes</option><option value="duplicate_of">is a duplicate of</option></select>
            <select value={rel.target} onChange={(e) => setRel({ ...rel, target: e.target.value })} aria-label="Other source"><option value="">Choose a source…</option>
              {all.filter((x) => x.id !== s.id).map((x) => <option key={x.id} value={x.id}>{x.stable_id} {x.title}</option>)}</select>
            <button className="btn btn-sm" disabled={!rel.target} onClick={async () => { const l = await P.createLink(rel.type, s.id, rel.target, { reason: "Source relation" }); if (l) { setRel({ ...rel, target: "" }); onSaved(); } }}>Link</button>
          </div>
        )}
      </section>
      <section>
        <h3>Passages (revision {s.passage_revision})</h3>
        {s.passages.map((p: any) => (
          <div key={p.id} className="passage"><div className="muted small">{p.locator} {p.heading} · {p.lang}</div><div>{p.body}</div></div>
        ))}
      </section>
      <section>
        <h3>Claims</h3>
        {!s.claims.length ? <p className="muted small">No claims extracted.</p> : s.claims.map((c: any) => (
          <div key={c.id} className="claim small">
            <div className="row gap"><button className="linkish" title="Open the claim to correct its wording or value" onClick={() => P.select(c.id)}><Id>{c.stable_id}</Id></button><span className="grow">{c.title}</span><span className={`pill ${c.attributes?.verification === "verified" ? "pill-ok" : "pill-warn"}`}>{c.attributes?.verification || "unverified"}</span>
              <button className="btn btn-sm" onClick={async () => setTrace(await api.get(`/api/claims/${c.id}/trace`))}>Trace</button></div>
          </div>
        ))}
        {trace && <div className="preview small"><b>{trace.claim?.stable_id}</b> comes from {trace.source?.stable_id} {trace.passage?.locator}, revision {trace.passage?.revision_no} (source now at {trace.source?.current_revision}):
          <blockquote>{trace.passage?.body}</blockquote>{trace.stale ? <div className="pill pill-warn">source text changed since extraction</div> : null}{trace.problem && <div className="pill pill-warn">{trace.problem}</div>}</div>}
      </section>
      {s.visibility === "restricted" && (
        <section>
          <h3>Who may read this</h3>
          {s.grants.length === 0 ? <p className="muted small">Only workspace owners see grants.</p> : s.grants.map((g: any) => (
            <div key={g.id} className="row gap small"><span className="grow">{g.display_name} <span className="muted">{g.handle}</span></span>
              {g.revoked_at ? <span className="muted">revoked {ago(g.revoked_at)}</span> : canWrite && <button className="btn btn-sm" onClick={async () => {
                try { await api.post(`/api/objects/${s.id}/revoke`, { handle: g.handle, reason: "Access review" }); toast(`Revoked ${g.handle}: takes effect on the next request`); onSaved(); } catch (e: any) { toast(e.message, "error"); }
              }}>Revoke</button>}</div>
          ))}
          {s.grants.length > 0 && canWrite && (
            <div className="row gap mt"><select value={grantTo} onChange={(e) => setGrantTo(e.target.value)} aria-label="Grant to">
              <option value="">Grant to…</option>{session.users.filter((u: any) => !s.grants.some((g: any) => g.handle === u.handle && !g.revoked_at)).map((u: any) => <option key={u.handle} value={u.handle}>{u.display_name}</option>)}</select>
              <button className="btn btn-sm" disabled={!grantTo} onClick={async () => { try { await api.post(`/api/objects/${s.id}/grants`, { handle: grantTo, purpose: "Access matrix" }); setGrantTo(""); onSaved(); } catch (e: any) { toast(e.message, "error"); } }}>Grant</button></div>
          )}
        </section>
      )}
    </div>
  );
}

function Ingestion() {
  const P = useProject();
  const { toast } = useApp();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/connectors`), [P.project.id]);
  const [result, setResult] = useState<Record<string, any>>({});
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading /></div>;
  const run = async (c: any, mode: string) => {
    try { const r = await api.post<any>(`/api/connectors/${c.id}/${mode === "retry" ? "retry" : "run"}`, mode === "retry" ? {} : { mode }); setResult({ ...result, [c.id]: r }); reload(); if (mode !== "preview") P.reload(); }
    catch (e: any) { toast(e.message, "error"); }
  };
  const faults = async (c: any, f: any, cred?: string) => { try { await api.post(`/api/connectors/${c.id}/faults`, { faults: f, credential_state: cred ?? c.credential_state }); reload(); } catch (e: any) { toast(e.message, "error"); } };
  const isLab = P.project.workspace_slug === "example-delta";
  return (
    <div className="pad col gap scroll">
      {!isLab && P.project.role === "owner" && <ConnectPanel onDone={() => { reload(); P.reload(); }} />}
      {!isLab && data.connectors.length === 0 && <p className="muted small">Nothing connected yet.</p>}
      {data.connectors.map((c: any) => {
        const r = result[c.id];
        return (
          <section key={c.id} className="card">
            <div className="row gap wrap"><b>{c.label}</b><span className="pill">{c.kind}</span>{c.simulated ? <span className="pill">simulated</span> : <span className="pill pill-ok">real</span>}
              {c.kind === "folder" ? <code className="small">{c.config?.path}</code> : <span className={`pill ${c.credential_state === "valid" ? "pill-ok" : "pill-error"}`}>credential {c.credential_state}</span>}
              <span className="muted small">{c.last_run ? `last run ${ago(c.last_run.finished_at || c.last_run.started_at)}` : "never run"}</span></div>
            {c.kind !== "webhook" ? (
              <div className="row gap wrap mt">
                <button className="btn btn-sm" onClick={() => run(c, "preview")} title="Show what a sync would do. Writes nothing.">Preview</button>
                <button className="btn btn-sm btn-primary" onClick={() => run(c, "sync")}>Sync</button>
                <button className="btn btn-sm" onClick={() => run(c, "replay")} title="Process every record again. Idempotent: nothing is imported twice.">Replay</button>
                {c.failed?.length > 0 && <button className="btn btn-sm" onClick={() => run(c, "retry")}>Retry {c.failed.length} failed</button>}
                <span className="grow" />
                {c.simulated && <><label className="small row gap">Rate-limit responses <input type="number" min={0} max={9} className="w-num" value={c.faults?.rate_limit_hits || 0} onChange={(e) => faults(c, { ...c.faults, rate_limit_hits: Number(e.target.value) })} /></label>
                <button className="btn btn-sm" onClick={() => faults(c, c.faults, c.credential_state === "valid" ? "revoked" : "valid")}>{c.credential_state === "valid" ? "Revoke credential" : "Re-authorise"}</button></>}
              </div>
            ) : <p className="muted small">POST items to <code>/api/projects/{P.project.id}/ingest/webhook</code> from the local n8n demo workflow (examples/n8n). Same validation and idempotency as the connectors.</p>}
            {c.failed?.length > 0 && (
              <div className="small mt"><b>Failed items</b>{c.failed.map((f: any) => (
                <div key={f.id} className="row gap"><code>{f.external_id}</code><span className="grow">{f.error_code}: {f.error}</span>
                  <button className="btn btn-sm btn-ghost" onClick={async () => { const why = prompt("Why skip this item?"); if (why) { await api.post(`/api/ingest-items/${f.id}/skip`, { reason: why }); reload(); } }}>Skip…</button></div>))}</div>
            )}
            {r && (
              <div className="run-log small mt">
                <div className="row gap wrap"><b>{r.mode}</b>{Object.entries(r.stats || {}).filter(([, v]) => v).map(([k, v]) => <span key={k} className="pill">{k} {String(v)}</span>)}</div>
                {(r.log || []).map((l: any, i: number) => <div key={i} className={`log-${l.level}`}>{l.code ? <code>{l.code}</code> : null} {l.external_id ? <code className="muted">{l.external_id}</code> : null} {l.message}</div>)}
              </div>
            )}
          </section>
        );
      })}
    </div>
  );
}

function ConnectPanel({ onDone }: { onDone: () => void }) {
  const P = useProject();
  const { toast } = useApp();
  const [repo, setRepo] = useState("");
  const [folder, setFolder] = useState({ path: "", label: "", approved: true });
  const [run, setRun] = useState({ commit: "", output: "" });
  const [busy, setBusy] = useState("");
  const [report, setReport] = useState<any>(null);
  const go = async (what: string, fn: () => Promise<any>) => {
    setBusy(what);
    try { const r = await fn(); setReport({ what, r }); onDone(); } catch (e: any) { toast(e.message, "error"); } finally { setBusy(""); }
  };
  const n = (c: any) => c ? Object.entries(c).filter(([, v]) => v).map(([k, v]) => `${v} ${k}`).join(", ") || "no change" : "";
  return (
    <section className="card col gap">
      <h3>Read a repository</h3>
      <p className="small muted">Components, tests, the database schema its migrations create, and its Markdown docs. Objects made this way are marked <i>observed</i> and point at the file and commit. Run it again after you commit: unchanged code changes nothing.</p>
      <div className="row gap wrap"><input className="grow" placeholder="Full path, e.g. ~/Developer/Cortex" value={repo} onChange={(e) => setRepo(e.target.value)} aria-label="Repository path" />
        <button className="btn btn-primary" disabled={!repo.trim() || !!busy} onClick={() => go("repo", () => api.post(`/api/projects/${P.project.id}/codebase/sync`, { path: repo }))}>{busy === "repo" ? "Reading…" : "Read repository"}</button></div>
      <h3>Connect a folder</h3>
      <p className="small muted">Markdown and text files become sources you can search. A changed file becomes a new revision; a deleted file is archived.</p>
      <div className="row gap wrap"><input className="grow" placeholder="Full path of a folder" value={folder.path} onChange={(e) => setFolder({ ...folder, path: e.target.value })} aria-label="Folder path" />
        <input placeholder="Name (optional)" value={folder.label} onChange={(e) => setFolder({ ...folder, label: e.target.value })} aria-label="Connector name" />
        <label className="small row gap" title="Approved sources can answer questions straight away. Otherwise each needs approving first."><input type="checkbox" checked={folder.approved} onChange={(e) => setFolder({ ...folder, approved: e.target.checked })} /> treat as approved</label>
        <button className="btn" disabled={!folder.path.trim() || !!busy} onClick={() => go("folder", async () => {
          const c = await api.post<any>(`/api/projects/${P.project.id}/connectors/folder`, { path: folder.path, label: folder.label, trust: folder.approved ? "approved" : "reviewed" });
          return api.post(`/api/connectors/${c.id}/run`, { mode: "sync" });
        })}>{busy === "folder" ? "Importing…" : "Connect and import"}</button></div>
      <h3>Record a test run</h3>
      <p className="small muted">Paste the full output of <code>swift run CortexSelfTest</code> and the commit it ran at. Each <code>✓</code> or <code>✗</code> line updates the matching test.</p>
      <div className="row gap wrap"><input placeholder="Commit (git rev-parse HEAD)" value={run.commit} onChange={(e) => setRun({ ...run, commit: e.target.value })} aria-label="Commit" className="w-label" /></div>
      <textarea rows={4} placeholder="✓ quick capture parses kind, tags, priority and due date …" value={run.output} onChange={(e) => setRun({ ...run, output: e.target.value })} aria-label="Test output" />
      <div><button className="btn" disabled={!run.output.trim() || !run.commit.trim() || !!busy} onClick={() => go("run", () => api.post(`/api/projects/${P.project.id}/test-runs`, run))}>Record run</button></div>
      {report && (
        <div className="run-log small">
          {report.what === "repo" && <>
            <div><b>{report.r.path}</b> at <code>{String(report.r.commit).slice(0, 7)}</code>{report.r.branch && report.r.branch !== "HEAD" ? ` on ${report.r.branch}` : ""}{report.r.uncommitted_files ? <span className="pill pill-warn">{report.r.uncommitted_files} uncommitted files: read as they are on disk</span> : null}</div>
            <div>Components: {n(report.r.components)} · Tests: {n(report.r.tests)}</div>
            {report.r.schema?.tables != null && <div>Schema: {report.r.schema.tables} tables, {report.r.schema.columns} columns ({report.r.schema.snapshot} snapshot) · {n(report.r.schema.objects)}</div>}
            {(report.r.schema?.notes || []).map((x: string, i: number) => <div key={i} className="muted">{x}</div>)}
            {report.r.docs && <div>Docs: {n({ imported: report.r.docs.imported, revised: report.r.docs.revised, unchanged: report.r.docs.unchanged, archived: report.r.docs.deleted })}</div>}
          </>}
          {report.what === "folder" && <div>{n(report.r.stats)}</div>}
          {report.what === "run" && <>
            <div>{report.r.runner} at <code>{report.r.commit.slice(0, 7)}</code>: {report.r.updated.filter((u: any) => u.outcome === "passed").length} passed, {report.r.updated.filter((u: any) => u.outcome === "failed").length} failed{report.r.summary?.checks_passed != null ? ` (${report.r.summary.checks_passed} checks passed, ${report.r.summary.checks_failed} failed)` : ""}</div>
            {report.r.unknown.length > 0 && <div className="muted">Not known as tests here (read the repository again?): {report.r.unknown.join("; ")}</div>}
            {report.r.not_in_run.length > 0 && <div className="muted">Not in this run: {report.r.not_in_run.length} test(s)</div>}
          </>}
        </div>
      )}
    </section>
  );
}

// ---------------------------------------------------------------- governance

export function GovernanceView() {
  const [tab, setTab] = useTab("tab", "quality");
  return (
    <div className="lab-view">
      <div className="toolbar"><Tabs tabs={[["quality", "Freshness and quality"], ["access", "Access review"], ["probe", "Permission probe"], ["rules", "Model rules"]]} value={tab} onChange={setTab} />
        <span className="muted small">Simulated identities only. Nothing here is organisational sign-off.</span></div>
      <div className="scroll">
        {tab === "quality" && <Quality />}{tab === "access" && <Access />}{tab === "probe" && <Probe />}{tab === "rules" && <Rules />}
      </div>
    </div>
  );
}

function Quality() {
  const P = useProject();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/quality`), [P.project.id, P.version]);
  const [open, setOpen] = useState<string | null>(null);
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading /></div>;
  return (
    <div className="pad col gap">
      <p className="muted small">As of {data.as_of}. Each measure counts records, not opinions; open one to see which.</p>
      <div className="measures">
        {data.measures.map((m: any) => (
          <button key={m.key} className={`measure ${m.numerator ? "bad" : "good"} ${open === m.key ? "on" : ""}`} onClick={() => setOpen(open === m.key ? null : m.key)}>
            <div className="measure-n">{m.numerator}<span className="muted"> / {m.denominator}</span></div><div className="small">{m.label}</div>
          </button>
        ))}
      </div>
      {open && (() => {
        const m = data.measures.find((x: any) => x.key === open);
        return !m.records.length ? <Empty title="Nothing to do here." /> : (
          <table className="grid"><thead><tr><th>Record</th><th>Why</th></tr></thead>
            <tbody>{m.records.map((r: any, i: number) => <tr key={i} className="clickable" onClick={() => r.id && P.select(r.id)}><td><Id>{r.stable_id}</Id> {r.title}</td><td className="small">{r.why}</td></tr>)}</tbody></table>
        );
      })()}
    </div>
  );
}

function Access() {
  const P = useProject();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/access-review`), [P.project.id, P.version]);
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading /></div>;
  const has = (h: string, sid: string) => data.grants.some((g: any) => g.handle === h && g.stable_id === sid);
  return (
    <div className="pad col gap">
      <p className="small">{data.note}</p>
      <div className="table-wrap"><table className="grid matrix">
        <thead><tr><th>Identity</th><th>Role</th>{data.restricted_sources.map((s: string) => <th key={s}>{s}</th>)}</tr></thead>
        <tbody>{data.members.map((m: any) => (
          <tr key={m.handle}><td>{m.display_name} {m.kind === "service" && <span className="pill">service</span>}</td><td className="small">{m.role}{m.role_label ? ` · ${m.role_label}` : ""}</td>
            {data.restricted_sources.map((s: string) => <td key={s} className={m.role === "owner" ? "muted small" : ""}>{m.role === "owner" ? "owner" : has(m.handle, s) ? "✓ read" : ""}</td>)}</tr>))}</tbody>
      </table></div>
      {data.matrix ? (
        <div><h3>Your access matrix compared with the grants</h3>
          {!data.discrepancies.length ? <div className="pill pill-ok">Matrix and grants agree</div> : data.discrepancies.map((d: any, i: number) => <div key={i} className="small">{d.message || JSON.stringify(d)}</div>)}</div>
      ) : <p className="muted small">Write an access matrix artefact in Practice (exercise 07) to compare intended access with actual grants.</p>}
      {data.missing_principals?.length > 0 && <p className="muted small">Identities without any restricted grant: {data.missing_principals.join(", ")}.</p>}
    </div>
  );
}

function Probe() {
  const P = useProject();
  const { toast } = useApp();
  const [r, setR] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  useEffect(() => { api.get<any>(`/api/projects/${P.project.id}/permission-probe`).then((x) => x?.probe && setR(x.probe)).catch(() => {}); }, [P.project.id]);
  const go = async () => { setBusy(true); try { setR(await api.post(`/api/projects/${P.project.id}/permission-probe`)); } catch (e: any) { toast(e.message, "error"); } setBusy(false); };
  return (
    <div className="pad col gap">
      <p className="small">For every identity and every restricted record it may not read, the probe tries each surface where the record could leak: direct read, search, autocomplete, graph, neighbours, snippets, export, cached results and the agent (MCP) interface.</p>
      <div className="row gap"><button className="btn btn-primary" onClick={go} disabled={busy}>{busy ? "Probing…" : "Run permission probe"}</button>
        {r && <span className={`pill ${r.leaks ? "pill-error" : "pill-ok"}`}>{r.leaks} leak{r.leaks === 1 ? "" : "s"} in {r.checked} checks</span>}{r?.at && <span className="muted small">{ago(r.at)}</span>}</div>
      {r && (
        <div className="table-wrap"><table className="grid matrix">
          <thead><tr><th>Identity</th><th>Record</th>{r.surfaces.map((s: string) => <th key={s}>{s}</th>)}</tr></thead>
          <tbody>{r.results.map((x: any, i: number) => (
            <tr key={i}><td className="small">{x.identity}</td><td><Id>{x.record}</Id></td>
              {r.surfaces.map((s: string) => <td key={s} className={x.surfaces[s] === "leak" ? "gap" : "small muted"}>{x.surfaces[s] === "leak" ? "LEAK" : x.surfaces[s] ? "ok" : "–"}</td>)}</tr>))}</tbody>
        </table></div>
      )}
    </div>
  );
}

function Rules() {
  const P = useProject();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/ontology/validate`), [P.project.id, P.version]);
  const [wo, setWo] = useState<any>(null);
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="pad"><Loading /></div>;
  return (
    <div className="pad col gap">
      <div className="row gap"><span className={`pill ${data.violations.length ? "pill-error" : "pill-ok"}`}>{data.violations.length} rule violation{data.violations.length === 1 ? "" : "s"}</span>
        {data.inferred_awaiting > 0 && <span className="pill pill-warn">{data.inferred_awaiting} inferred link{data.inferred_awaiting === 1 ? "" : "s"} awaiting review</span>}
        <button className="btn btn-sm" onClick={async () => setWo(await api.get(`/api/projects/${P.project.id}/ontology/work-order/WO-001`))}>Answer the WO-001 questions from the graph</button></div>
      {data.violations.map((v: any, i: number) => <div key={i} className="banner warn small"><b>{v.rule || v.code}</b> {v.message} {v.object && <Id>{v.object}</Id>}</div>)}
      {wo && <div className="preview small"><p><b>{wo.summary}</b></p><p>Approver: {wo.approver || "unknown"}. Evidence: {wo.evidence?.length ? wo.evidence.join(", ") : "none linked"}.</p><p className="muted">{(wo.path || []).join(" → ")}</p></div>}
      <h3>Relation guide</h3>
      <table className="grid"><thead><tr><th>Relation</th><th>Means</th><th>Example</th></tr></thead>
        <tbody>{data.relations.map((r: any) => <tr key={r.key}><td>{r.label}</td><td className="small">{r.meaning}</td><td className="small muted">{r.example}</td></tr>)}</tbody></table>
    </div>
  );
}

// ---------------------------------------------------------------- retrieval and evaluation

export function RetrievalView() {
  const P = useProject();
  const isLab = P.project.workspace_slug === "example-delta";
  const [tab, setTab] = useTab("tab", "ask");
  const tabs: [string, string][] = [["ask", "Ask"], ["compare", "Compare runs"], ["answers", "Saved answers"]];
  if (isLab) tabs.push(["eval", "Evaluation"]);
  return (
    <div className="lab-view">
      <div className="toolbar"><Tabs tabs={tabs} value={tab} onChange={setTab} />
        <span className="muted small">Deterministic, offline retrieval: the same question and the same records give the same answer.</span></div>
      <div className="scroll">{tab === "ask" && <Ask />}{tab === "compare" && <CompareRuns />}{tab === "answers" && <Answers />}{tab === "eval" && <Evaluation />}</div>
    </div>
  );
}

function Personas({ value, onChange }: { value: string; onChange: (v: string) => void }) {
  const { session } = useApp();
  return (
    <select value={value} onChange={(e) => onChange(e.target.value)} aria-label="Ask as">
      <option value="">Myself</option>
      {(session.users as any[]).filter((u) => u.simulated).map((u) => <option key={u.handle} value={u.handle}>{u.display_name}</option>)}
    </select>
  );
}

export function AnswerCard({ r }: { r: any }) {
  const a = r.answer;
  return (
    <div className={`answer answer-${a.status}`}>
      <div className="row gap wrap"><span className={`pill ${a.status === "answered" ? "pill-ok" : "pill-warn"}`}>{a.status}{a.reason ? `: ${a.reason.replace(/_/g, " ")}` : ""}</span>
        <span className="muted small">as {r.subject.display_name} · in force on {r.as_of} · {r.latency_ms} ms{r.redacted ? " · redacted for you" : ""}</span></div>
      <div className="answer-text">{a.text.split("\n").map((l: string, i: number) => <p key={i}>{l}</p>)}</div>
      {a.conflicts?.length > 0 && <div className="small">{a.conflicts.map((c: any, i: number) => <div key={i} className={c.resolved ? "muted" : "warn"}>{c.key}: {c.values.map((v: any) => `${v.source} ${v.value}`).join(" vs ")}. {c.note}</div>)}</div>}
      {a.uncertainty?.length > 0 && <ul className="small uncertainty">{a.uncertainty.map((u: string, i: number) => <li key={i}>{u}</li>)}</ul>}
    </div>
  );
}

function RunDetail({ r }: { r: any }) {
  const P = useProject();
  return (
    <div className="col gap">
      <AnswerCard r={r} />
      {r.expansions?.length > 0 && <div className="small">Vocabulary: {r.expansions.map((e: any) => <span key={e.stable_id + e.matched} className="pill pill-soft">“{e.matched}” → {e.stable_id} {e.concept}</span>)}</div>}
      <h3>Passages used</h3>
      {!r.passages.length ? <p className="muted small">None qualified.</p> : r.passages.map((p: any) => (
        <div key={p.passage_id} className="passage">
          <div className="row gap wrap small"><button className="linkish" title="Open the source, its owner and what it affects" onClick={() => P.select(p.source_id)}><Id>{p.source}</Id></button><b>{p.locator} {p.heading}</b><span className="muted">score {p.score} · covers {Math.round(p.coverage * 100)}% · {p.authority} · {p.effective}</span></div>
          <div>{p.text}</div><div className="muted small">{p.rationale.join(" · ")}</div>
        </div>
      ))}
      {r.by_meaning && (
        <details className="small" open><summary>Closest in meaning{r.by_meaning.model ? ` (${r.by_meaning.model}, on this computer)` : ""}</summary>
          <p className="muted">{r.by_meaning.detail}</p>
          {r.by_meaning.passages.map((m: any, i: number) => <div key={i}><button className="linkish" onClick={() => P.select(m.source_id)}><Id>{m.source}</Id></button> {m.locator} {m.heading} <span className="muted">similarity {m.similarity}</span></div>)}</details>
      )}
      {r.near_misses?.length > 0 && <div className="small muted">Closest passages that did not qualify: {r.near_misses.map((n: any) => `${n.source} ${n.locator} (covers ${Math.round(n.coverage * 100)}%)`).join(", ")}</div>}
      {r.excluded?.length > 0 && (
        <details className="small"><summary>{r.excluded.length} source{r.excluded.length === 1 ? "" : "s"} not eligible</summary>
          <ul>{r.excluded.map((x: any) => <li key={x.source}><Id>{x.source}</Id> {x.title}: {x.reason}</li>)}</ul></details>
      )}
      {r.hidden && <p className="small muted">Owner diagnostics: {r.hidden.count} record{r.hidden.count === 1 ? "" : "s"} hidden from this identity{r.hidden.sources?.length ? ` (${r.hidden.sources.map((h: any) => h.source).join(", ")})` : ""}.</p>}
    </div>
  );
}

function Ask() {
  const P = useProject();
  const { toast } = useApp();
  const [q, setQ] = useState(P.params.get("q") || "");
  const [who, setWho] = useState(P.project.workspace_slug === "example-delta" ? "dps-ops" : "");
  const [asOf, setAsOf] = useState("");
  const [label, setLabel] = useState("");
  const [diag, setDiag] = useState(false);
  const [meaning, setMeaning] = useState(false);
  const [r, setR] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  const isOwner = P.project.role === "owner";
  const { session } = useApp();
  const [ai, setAi] = useState<any>(null);
  const [thinking, setThinking] = useState(false);
  const lab = P.project.workspace_slug === "example-delta";
  const askClaude = async () => {
    if (!q.trim()) return;
    setThinking(true); setAi(null);
    try { setAi(await api.post(`/api/projects/${P.project.id}/assist/ask`, { query: q })); }
    catch (e: any) { toast(e.message, "error"); }
    setThinking(false);
  };
  const go = async () => {
    if (!q.trim()) return;
    setBusy(true);
    try { setR(await api.post(`/api/projects/${P.project.id}/ask`, { query: q, as_user: who || null, as_of: asOf || null, label, diagnostics: diag, semantic: meaning })); }
    catch (e: any) { toast(e.message, "error"); }
    setBusy(false);
  };
  return (
    <div className="pad col gap">
      <div className="ask-form">
        <input className="grow" placeholder="Ask a question, e.g. spoedreparatie, or: Can I approve €3,200 for an emergency repair?" value={q} onChange={(e) => setQ(e.target.value)} onKeyDown={(e) => e.key === "Enter" && go()} aria-label="Question" />
        {isOwner && P.project.workspace_slug === "example-delta" && <label className="small">as <Personas value={who} onChange={setWho} /></label>}
        <label className="small">in force on <input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
        <input className="w-label" placeholder="Run label (optional)" value={label} onChange={(e) => setLabel(e.target.value)} />
        {isOwner && <label className="small row gap" title="Show what was hidden from this identity. Owners only."><input type="checkbox" checked={diag} onChange={(e) => setDiag(e.target.checked)} /> diagnostics</label>}
        {session.embed_model && <label className="small row gap" title="Also list the passages closest in meaning, with the model on this computer. The answer does not use them."><input type="checkbox" checked={meaning} onChange={(e) => setMeaning(e.target.checked)} /> by meaning</label>}
        {!lab && session.llm?.provider !== "off" && <button className="btn btn-primary" onClick={askClaude} disabled={thinking || !q.trim()}
          title={session.llm?.billing || ""}>{thinking ? "Reading…" : session.llm?.provider === "ollama" ? "Ask local model" : "Ask Claude"}</button>}
        <button className={`btn ${!lab && session.llm?.provider !== "off" ? "" : "btn-primary"}`} onClick={go} disabled={busy || !q.trim()}>{busy ? "Searching…" : lab ? "Ask" : "Find passages"}</button>
      </div>
      {ai && (
        <div className="card pad col gap ai-answer">
          <div className="row gap"><b>{ai.llm?.provider === "ollama" ? "Local model" : "Claude"}</b><span className="pill">{ai.status?.replace(/_/g, " ")}</span>
            {ai.llm && <span className="muted small">{ai.llm.model} via {({ "claude-code": "Claude Code", ollama: "Ollama on this computer" } as any)[ai.llm.provider] || "Anthropic API"} · {ai.llm.seconds}s</span>}</div>
          <div className="pre-wrap">{ai.answer}</div>
          {ai.citations?.length > 0 && <div className="small"><b>Sources</b> {ai.citations.map((c: any) => <span key={c.source + c.locator} className="pill pill-soft">{c.source} {c.locator} · {c.title}</span>)}</div>}
          {ai.gaps?.length > 0 && <div className="small"><b>Not in the sources</b><ul>{ai.gaps.map((g: string, i: number) => <li key={i}>{g}</li>)}</ul></div>}
          {ai.dropped_citations?.length > 0 && <div className="small muted">Claude cited {ai.dropped_citations.join(", ")}, which it was not given; those were left out.</div>}
          <div className="muted small">Claude saw only the {ai.retrieval?.passages?.length || 0} passages you may read, listed under Find passages.</div>
        </div>
      )}
      {isOwner && P.project.workspace_slug === "example-delta" && <p className="muted small">Asking as a persona previews what that simulated identity would see. The server applies its permissions, not yours.</p>}
      {r && (
        <>
          <div className="row gap"><span className="muted small">Saved as run {r.run_id?.slice(0, 8)}</span>
            <button className="btn btn-sm" onClick={async () => { try { await api.post(`/api/runs/${r.run_id}/save-answer`); toast("Answer saved. It will be flagged if its sources change."); } catch (e: any) { toast(e.message, "error"); } }}>Save answer for reuse</button></div>
          <RunDetail r={r} />
        </>
      )}
    </div>
  );
}

function CompareRuns() {
  const P = useProject();
  const { toast } = useApp();
  const runs = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/runs`), [P.project.id]);
  const comps = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/comparisons`), [P.project.id]);
  const [a, setA] = useState(""); const [b, setB] = useState("");
  const [cmp, setCmp] = useState<any>(null);
  const [note, setNote] = useState("");
  const [full, setFull] = useState<any[]>([]);
  useEffect(() => {
    setCmp(null); setFull([]);
    if (a && b) {
      api.get(`/api/runs/compare?a=${a}&b=${b}`).then(setCmp).catch((e) => toast(e.message, "error"));
      Promise.all([api.get(`/api/runs/${a}`), api.get(`/api/runs/${b}`)]).then(setFull).catch(() => {});
    }
  }, [a, b]); // eslint-disable-line react-hooks/exhaustive-deps
  if (runs.error) return <div className="pad"><ErrorBox error={runs.error} /></div>;
  if (!runs.data) return <div className="pad"><Loading /></div>;
  const list: any[] = runs.data.runs;
  const opt = (x: any) => `${x.label ? x.label + " · " : ""}${x.query.slice(0, 50)} · ${x.as_user} · ${ago(x.created_at)}`;
  return (
    <div className="pad col gap">
      {!list.length ? <Empty title="No runs yet.">Ask a question first; every question is saved as a run you can compare.</Empty> : (
        <div className="row gap wrap">
          <select value={a} onChange={(e) => setA(e.target.value)} aria-label="Before"><option value="">Before…</option>{list.map((x) => <option key={x.id} value={x.id}>{opt(x)}</option>)}</select>
          <select value={b} onChange={(e) => setB(e.target.value)} aria-label="After"><option value="">After…</option>{list.map((x) => <option key={x.id} value={x.id}>{opt(x)}</option>)}</select>
        </div>
      )}
      {cmp && (
        <>
          <div className="card small">
            <b>{cmp.same_question ? "Same question" : "Different questions"}</b> · {cmp.before.sources.join(", ") || "abstained"} → {cmp.after.sources.join(", ") || "abstained"}
            {cmp.status_changed && <> · status {cmp.before.status} → {cmp.after.status}</>}
            {cmp.passages_added.length > 0 && <div>Added: {cmp.passages_added.map((x: string[]) => x.join(" ")).join(", ")}</div>}
            {cmp.passages_removed.length > 0 && <div>Removed: {cmp.passages_removed.map((x: string[]) => x.join(" ")).join(", ")}</div>}
            {cmp.before.state !== cmp.after.state && <div className="muted">The records changed between the two runs (state {cmp.before.state} → {cmp.after.state}).</div>}
          </div>
          {full.length === 2 && <div className="side-by-side">{full.map((r: any, i: number) => <div key={i} className="card"><h3>{i === 0 ? "Before" : "After"}</h3><RunDetail r={r} /></div>)}</div>}
          <div className="row gap"><input className="grow" placeholder="What changed and why the result moved" value={note} onChange={(e) => setNote(e.target.value)} />
            <button className="btn btn-primary" disabled={!note.trim()} onClick={async () => { try { await api.post(`/api/projects/${P.project.id}/comparisons`, { before_run_id: a, after_run_id: b, note }); toast("Comparison saved as evidence"); setNote(""); comps.reload(); } catch (e: any) { toast(e.message, "error"); } }}>Save comparison</button></div>
        </>
      )}
      <h3>Saved comparisons</h3>
      {!comps.data?.comparisons?.length ? <p className="muted small">None yet.</p> : comps.data.comparisons.map((c: any) => (
        <div key={c.id} className="row gap small"><span className="grow">{c.note}</span><span>{(c.before?.sources || []).join(", ") || "abstained"} → {(c.after?.sources || []).join(", ") || "abstained"}</span><span className="muted">{ago(c.created_at)}</span></div>
      ))}
    </div>
  );
}

function Answers() {
  const P = useProject();
  const { toast } = useApp();
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/answers`), [P.project.id, P.version]);
  if (error) return <div className="pad"><ErrorBox error={error} /></div>;
  if (!data) return <div className="pad"><Loading /></div>;
  return (
    <div className="pad col gap">
      <p className="muted small">A saved answer is re-checked against its sources every time it is shown: a changed passage, a superseded source or lost access flags it.</p>
      {!data.answers.length ? <Empty title="No saved answers." /> : data.answers.map((a: any) => (
        <div key={a.id} className="card">
          <div className="row gap wrap"><b className="grow">{a.query}</b><span className={`pill ${a.status === "current" ? "pill-ok" : "pill-warn"}`}>{a.status.replace("_", " ")}</span><span className="muted small">as {a.as_user} · validated {ago(a.validated_at)}</span>
            {a.status !== "current" && <button className="btn btn-sm" onClick={async () => { try { await api.post(`/api/answers/${a.id}/revalidate`); toast("Revalidated against current sources"); reload(); } catch (e: any) { toast(e.message, "error"); } }}>Revalidate</button>}</div>
          {a.reasons?.length > 0 && <ul className="small">{a.reasons.map((r: string, i: number) => <li key={i}>{r}</li>)}</ul>}
          <div className="small">{a.answer?.text}</div>
        </div>
      ))}
    </div>
  );
}

function Evaluation() {
  const P = useProject();
  const { toast } = useApp();
  const runs = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/eval/runs`), [P.project.id]);
  const [label, setLabel] = useState("");
  const [busy, setBusy] = useState(false);
  const [sel, setSel] = useState<any>(null);
  const [cmp, setCmp] = useState<any>(null);
  const [pick, setPick] = useState<string[]>([]);
  const isOwner = P.project.role === "owner";
  const { session } = useApp();
  const [meaning, setMeaning] = useState(false);
  const [judging, setJudging] = useState<{ key: string; note: string } | null>(null);
  const judge = async (key: string, verdict: string, note: string) => {
    try { await api.post(`/api/eval/runs/${sel.id}/judge`, { key, verdict, note }); setSel(await api.get(`/api/eval/runs/${sel.id}`)); setJudging(null); toast("Your judgement is saved with this run"); }
    catch (e: any) { toast(e.message, "error"); }
  };
  const go = async () => { setBusy(true); try { const r = await api.post<any>(`/api/projects/${P.project.id}/eval/runs`, { label, semantic: meaning }); setSel(r); setLabel(""); runs.reload(); } catch (e: any) { toast(e.message, "error"); } setBusy(false); };
  useEffect(() => { setCmp(null); if (pick.length === 2) api.get(`/api/eval/compare?a=${pick[0]}&b=${pick[1]}`).then(setCmp).catch(() => {}); }, [pick]);
  const metric = (m: any) => m && (
    <div className="measures">
      {[["top3", "right source in top 3"], ["abstention", "abstained when it should"], ["unauthorised_disclosures", "unauthorised disclosures"], ["forbidden_citations", "forbidden citations"], ["answer_match", "answer content matches"], ["citation_support_rate", "answered with the right citation"], ["latency_ms_median", `ms median, ${m.latency_ms_max} ms slowest`], ...(m.by_meaning_top3 ? [["by_meaning_top3", "right source in top 3, by meaning only"]] : []), ["passed", `of ${m.questions} questions pass`]].map(([k, l]) => (
        <div key={k} className={`measure ${(k === "unauthorised_disclosures" || k === "forbidden_citations") ? (m[k] ? "bad" : "good") : ""}`}><div className="measure-n">{k === "citation_support_rate" && m[k] != null ? `${Math.round(m[k] * 100)}%` : String(m[k])}</div><div className="small">{l}</div></div>))}
    </div>
  );
  return (
    <div className="pad col gap">
      <p className="small">The held-out questions and their expected sources live in a separate store that retrieval cannot read. Run before and after a change, then compare.</p>
      {isOwner ? <div className="row gap"><input placeholder="Label, e.g. before synonym" value={label} onChange={(e) => setLabel(e.target.value)} /><button className="btn btn-primary" onClick={go} disabled={busy}>{busy ? "Running every question…" : "Run evaluation"}</button>
        {session.embed_model && <label className="small row gap"><input type="checkbox" checked={meaning} onChange={(e) => setMeaning(e.target.checked)} /> also score {session.embed_model}</label>}</div>
        : <p className="muted small">Only the workspace owner runs the held-out evaluation.</p>}
      {runs.data?.runs?.length > 0 && (
        <table className="grid"><thead><tr><th>Compare</th><th>Run</th><th>Passed</th><th>Top 3</th><th>Abstention</th><th>Disclosures</th><th>When</th></tr></thead>
          <tbody>{runs.data.runs.map((r: any) => (
            <tr key={r.id} className="clickable"><td><input type="checkbox" checked={pick.includes(r.id)} onChange={(e) => setPick(e.target.checked ? [...pick, r.id].slice(-2) : pick.filter((x) => x !== r.id))} aria-label="Pick for comparison" /></td>
              <td onClick={async () => setSel(await api.get(`/api/eval/runs/${r.id}`))}>{r.label || r.id.slice(0, 8)}</td><td>{r.metrics.passed}/{r.metrics.questions}</td><td>{r.metrics.top3}</td><td>{r.metrics.abstention}</td><td>{r.metrics.unauthorised_disclosures}</td><td className="muted small">{ago(r.created_at)}</td></tr>))}</tbody></table>
      )}
      {cmp && <div className="card small"><b>Comparison</b> fixed: {cmp.fixed.join(", ") || "none"} · regressed: {cmp.regressed.join(", ") || "none"} · still failing: {cmp.still_failing.join(", ") || "none"}</div>}
      {sel && (
        <div className="col gap">
          <h3>{sel.label || "Run"} · {ago(sel.created_at)}</h3>{metric(sel.metrics)}
          <table className="grid"><thead><tr><th>Q</th><th>Category</th><th>As</th><th>Result</th><th>Returned</th><th>Expected</th><th>Your judgement</th></tr></thead>
            <tbody>{sel.results.map((x: any) => (
              <React.Fragment key={x.key}><tr className={x.retrieval_ok ? "" : "selected"}><td>{x.key}</td><td className="small">{x.category.replace("_", " ")}</td><td className="small">{x.as_user}</td>
                <td><span className={`pill ${x.retrieval_ok ? "pill-ok" : "pill-error"}`}>{x.retrieval_ok ? "pass" : "fail"}</span> <span className="small muted">{x.status}</span></td>
                <td className="small">{x.returned.join(", ")}</td><td className="small">{x.expected.join(", ") || "abstain"}</td>
                <td className="small">{x.human ? <span className="pill pill-ok">{x.human.verdict}</span> : null} <button className="btn btn-sm" aria-expanded={judging?.key === x.key} onClick={() => setJudging(judging?.key === x.key ? null : { key: x.key, note: x.human?.note || "" })}>{x.human ? "Change" : "Read and judge"}</button></td></tr>
              {judging?.key === x.key && <tr><td colSpan={7}><div className="col gap pad-sm"><b>{x.question}</b><div className="pre-wrap">{x.answer}</div><div className="muted small">What a good answer contains: {x.rubric || "no rubric recorded"}</div>
                <input placeholder="Why" value={judging!.note} onChange={(e) => setJudging({ key: x.key, note: e.target.value })} aria-label="Reason for your judgement" />
                <div className="row gap">{["correct", "partly", "incorrect"].map((v) => <button key={v} className="btn btn-sm" onClick={() => judge(x.key, v, judging!.note)}>{v === "partly" ? "Partly correct" : v[0].toUpperCase() + v.slice(1)}</button>)}</div></div></td></tr>}
              </React.Fragment>))}</tbody></table>
        </div>
      )}
    </div>
  );
}
