// Model Library: a portfolio catalogue of models, and per project a model editor with several perspectives on one structure.
import React, { memo, useEffect, useMemo, useState } from "react";
import { ReactFlow, ReactFlowProvider, Background, Controls, Handle, Position, MarkerType, type Node, type Edge } from "@xyflow/react";
import "@xyflow/react/dist/style.css";
import { api, ApiError } from "./api";
import { useProject } from "./Project";
import { MermaidDiagram } from "./MermaidDiagram";
import { ago, download, Empty, ErrorBox, href, Id, Loading, navigate, useApp, useAsync } from "./util";

type St = { nodes: { id: string; kind: string; label: string; attrs: any; group?: string }[]; edges: { id: string; source: string; target: string; kind: string; label: string; attrs: any }[]; groups: { id: string; label: string }[] };

const STATUS_PILL: Record<string, string> = { approved: "pill-ok", "changed since approval": "pill-warn", draft: "" };
export const statusLabel = (s: string) => ({ approved: "approved", changed_since_approval: "changed since approval", draft: "draft" } as any)[s] || s;

// ---------------------------------------------------------------- automatic layout (layered, deterministic)

export function autoLayout(st: St, dir: "TB" | "LR" = "TB"): Record<string, { x: number; y: number }> {
  const ids = st.nodes.map((n) => n.id);
  const out = new Map<string, string[]>(ids.map((i) => [i, []]));
  const indeg = new Map<string, number>(ids.map((i) => [i, 0]));
  st.edges.forEach((e) => { if (out.has(e.source) && indeg.has(e.target) && e.source !== e.target) { out.get(e.source)!.push(e.target); indeg.set(e.target, indeg.get(e.target)! + 1); } });
  const layer = new Map<string, number>();
  const queue = ids.filter((i) => indeg.get(i) === 0);
  const seen = new Set<string>();
  queue.forEach((i) => layer.set(i, 0));
  // longest-path layering on the acyclic part; nodes in cycles get placed after their first visited parent
  while (queue.length) {
    const n = queue.shift()!;
    if (seen.has(n)) continue;
    seen.add(n);
    for (const m of out.get(n)!) {
      layer.set(m, Math.max(layer.get(m) ?? 0, (layer.get(n) ?? 0) + 1));
      indeg.set(m, indeg.get(m)! - 1);
      if (indeg.get(m)! <= 0) queue.push(m);
    }
  }
  ids.forEach((i) => { if (!layer.has(i)) layer.set(i, 0); });
  const byLayer = new Map<number, string[]>();
  ids.forEach((i) => { const l = layer.get(i)!; byLayer.set(l, [...(byLayer.get(l) || []), i]); });
  const pos: Record<string, { x: number; y: number }> = {};
  const GAP_A = 250, GAP_B = 120;
  [...byLayer.keys()].sort((a, b) => a - b).forEach((l) => {
    const row = byLayer.get(l)!.sort((a, b) => (st.nodes.find((n) => n.id === a)!.group || "").localeCompare(st.nodes.find((n) => n.id === b)!.group || "") || a.localeCompare(b));
    row.forEach((id, k) => {
      const off = (k - (row.length - 1) / 2);
      pos[id] = dir === "TB" ? { x: off * GAP_A, y: l * GAP_B } : { x: l * GAP_A, y: off * GAP_B };
    });
  });
  return pos;
}

const KIND_SHAPE: Record<string, string> = { decision: "diamond", terminal: "pill", event: "pill", entity: "entity", db_table: "entity", endpoint: "pill", schema: "entity" };

const ModelNode = memo(({ data }: any) => {
  const cols: any[] = data.attrs?.columns || [];
  return (
    <div className={`mnode shape-${KIND_SHAPE[data.kind] || "box"}`} title={`${data.kind}: ${data.label}`}>
      <Handle type="target" position={data.dir === "LR" ? Position.Left : Position.Top} />
      <div className="mnode-kind">{data.kind.replace(/_/g, " ")}</div>
      <div className="mnode-label">{data.label}</div>
      {cols.length > 0 && (
        <div className="mnode-cols">
          {cols.slice(0, 8).map((c) => <div key={c.name}><span className={c.pk ? "pk" : c.fk ? "fk" : ""}>{c.name}</span> <span className="muted">{c.type}</span></div>)}
          {cols.length > 8 && <div className="muted">+{cols.length - 8} more</div>}
        </div>
      )}
      <Handle type="source" position={data.dir === "LR" ? Position.Right : Position.Bottom} />
    </div>
  );
});

function Diagram({ st, positions, dir, onMove }: { st: St; positions: Record<string, { x: number; y: number }>; dir: "TB" | "LR"; onMove: (id: string, x: number, y: number) => void }) {
  const nodes: Node[] = st.nodes.map((n) => ({ id: n.id, type: "m", position: positions[n.id] || { x: 0, y: 0 }, data: { ...n, dir } }));
  const edges: Edge[] = st.edges.map((e) => ({
    id: e.id, source: e.source, target: e.target, label: e.label || undefined, markerEnd: { type: MarkerType.ArrowClosed, width: 16, height: 16 },
    style: e.attrs?.style === "dotted" ? { strokeDasharray: "4 3" } : undefined, labelBgPadding: [4, 2], labelStyle: { fontSize: 11 },
  }));
  const [ns, setNs] = useState(nodes);
  useEffect(() => setNs(nodes), [st, positions, dir]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <ReactFlow nodes={ns} edges={edges} nodeTypes={{ m: ModelNode }} fitView minZoom={0.1} proOptions={{ hideAttribution: true }}
      onNodesChange={(ch) => setNs((cur) => cur.map((n) => { const c: any = ch.find((x: any) => x.id === n.id && x.type === "position" && x.position); return c ? { ...n, position: c.position } : n; }))}
      onNodeDragStop={(_, n) => onMove(n.id, n.position.x, n.position.y)} nodesConnectable={false}>
      <Background gap={20} size={1} /><Controls showInteractive={false} />
    </ReactFlow>
  );
}

// ---------------------------------------------------------------- perspectives

function Perspective({ m, pv, onLayout }: { m: any; pv: string; onLayout: (positions: any) => void }) {
  const data = m.perspectives[pv];
  const st: St = m.attributes.structure || { nodes: [], edges: [], groups: [] };
  const dir: "TB" | "LR" = (st as any).attrs?.direction === "LR" || m.kind === "n8n_workflow" ? "LR" : "TB";
  const saved = m.layouts?.[pv] || m.layouts?.diagram;
  const [pos, setPos] = useState<Record<string, { x: number; y: number }>>(() => ({ ...autoLayout(st, dir), ...(saved || {}) }));
  const [dirty, setDirty] = useState(false);
  useEffect(() => { setPos({ ...autoLayout(st, dir), ...(saved || {}) }); setDirty(false); }, [m.revision_no, pv]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!data) return <Empty title="Not available" />;
  if (data.error) return <ErrorBox error={{ message: data.error }} />;
  if (pv === "diagram") {
    return (
      <div className="persp-diagram">
        <div className="toolbar">
          <span className="muted small">Drag to arrange. Positions are kept per perspective; the structure does not change.</span>
          <span className="grow" />
          <button className="btn btn-sm" onClick={() => { setPos(autoLayout(st, dir)); setDirty(true); }}>Automatic layout</button>
          <button className="btn btn-sm btn-primary" disabled={!dirty} onClick={() => { onLayout(pos); setDirty(false); }}>Save layout</button>
        </div>
        <ReactFlowProvider><Diagram st={st} positions={pos} dir={dir} onMove={(id, x, y) => { setPos((p) => ({ ...p, [id]: { x, y } })); setDirty(true); }} /></ReactFlowProvider>
      </div>
    );
  }
  if (pv === "tree") return <TreePerspective st={st} />;
  if (pv === "table") {
    const label = (id: string) => st.nodes.find((n) => n.id === id)?.label || id;
    return (
      <div className="table-wrap">
        <table className="grid">
          <thead><tr><th>Element</th><th>Kind</th><th>Group</th><th>Details</th></tr></thead>
          <tbody>{st.nodes.map((n) => (
            <tr key={n.id}><td><code>{n.id}</code> {n.label !== n.id && n.label}</td><td>{n.kind}</td><td>{n.group || ""}</td>
              <td className="small">{n.attrs?.columns ? n.attrs.columns.map((c: any) => `${c.name} ${c.type}${c.pk ? " PK" : ""}${c.fk ? " FK" : ""}`).join(", ") : Object.entries(n.attrs || {}).filter(([, v]) => typeof v !== "object").map(([k, v]) => `${k}: ${v}`).join(" · ")}</td></tr>
          ))}</tbody>
        </table>
        <table className="grid">
          <thead><tr><th>From</th><th>Relationship</th><th>To</th></tr></thead>
          <tbody>{st.edges.map((e) => <tr key={e.id}><td>{label(e.source)}</td><td>{e.label || e.kind.replace(/_/g, " ")}</td><td>{label(e.target)}</td></tr>)}</tbody>
        </table>
      </div>
    );
  }
  if (pv === "steps") return (
    <ol className="steps pad">{data.steps.map((s: any) => (
      <li key={s.id}><b>{s.label}</b> <span className="muted small">{s.kind}</span>
        {s.next.length > 0 && <ul>{s.next.map((n: any, i: number) => <li key={i} className="small">{n.when ? <><i>{n.when}</i> → </> : "→ "}{n.to}</li>)}</ul>}</li>))}
    </ol>
  );
  if (pv === "matrix") return (
    <div className="table-wrap">
      <table className="grid matrix">
        <thead><tr><th />{data.columns.map((c: any) => <th key={c.id} title={c.label}>{c.id}</th>)}</tr></thead>
        <tbody>{data.rows.map((r: any) => (
          <tr key={r.id}><th className="row-h" title={r.label}>{r.id}</th>
            {data.columns.map((c: any) => <td key={c.id} className="small">{(data.cells[`${r.id}|${c.id}`] || []).join(", ")}</td>)}</tr>))}</tbody>
      </table>
    </div>
  );
  if (data.format === "mermaid") return <div className="persp-text"><MermaidDiagram code={data.text} name={m.stable_id} /></div>;
  return (
    <div className="persp-text">
      <div className="toolbar"><span className="muted small">{data.format} · generated from the structure{["original"].includes(pv) ? " (original file)" : ""}</span><span className="grow" />
        <button className="btn btn-sm" onClick={() => navigator.clipboard?.writeText(data.text)}>Copy</button>
        <button className="btn btn-sm" onClick={() => download(`${m.stable_id}.${({ sql: "sql", mermaid: "mmd", turtle: "ttl", json: "json" } as any)[data.format] || "txt"}`, data.text, "text/plain")}>Download</button></div>
      <pre className="code">{data.text}</pre>
    </div>
  );
}

function TreePerspective({ st }: { st: St }) {
  const kids = new Map<string, string[]>();
  const hasParent = new Set<string>();
  st.edges.filter((e) => e.kind === "broader").forEach((e) => { kids.set(e.target, [...(kids.get(e.target) || []), e.source]); hasParent.add(e.source); });
  const label = (id: string) => st.nodes.find((n) => n.id === id)?.label || id;
  const roots = st.nodes.filter((n) => !hasParent.has(n.id)).map((n) => n.id);
  const Item = ({ id, depth }: { id: string; depth: number }): any => (
    <li><span>{label(id)}</span> <code className="muted">{id}</code>
      {depth < 8 && (kids.get(id) || []).length > 0 && <ul>{kids.get(id)!.map((k) => <Item key={k} id={k} depth={depth + 1} />)}</ul>}</li>
  );
  return <ul className="tree pad">{roots.map((r) => <Item key={r} id={r} depth={0} />)}</ul>;
}

// ---------------------------------------------------------------- model editor

function ModelEditor({ id, onChanged }: { id: string; onChanged: () => void }) {
  const { toast } = useApp();
  const { data: m, error, reload } = useAsync(() => api.get<any>(`/api/models/${id}`), [id]);
  const [pv, setPv] = useState<string>("");
  const [mode, setMode] = useState<"view" | "source" | "structure" | "approve">("view");
  const [text, setText] = useState("");
  const [reason, setReason] = useState("");
  const [err, setErr] = useState<any>(null);
  useEffect(() => { if (m && !m.perspectives[pv]) setPv(Object.keys(m.perspectives)[0]); }, [m]); // eslint-disable-line react-hooks/exhaustive-deps
  if (error) return <div className="pad"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!m) return <div className="pad"><Loading label="Opening model" /></div>;
  const a = m.attributes;
  const save = async (kind: "source" | "structure") => {
    setErr(null);
    try {
      let structure: any;
      if (kind === "structure") {
        try { structure = JSON.parse(text); } catch (e: any) { setErr({ message: `Not valid JSON: ${e.message}` }); return; }
      }
      await api.put(`/api/models/${id}/${kind}`, kind === "source" ? { expected_version: m.lock_version, text, reason } : { expected_version: m.lock_version, structure, reason });
      toast(`Saved ${m.stable_id} as a new revision`); setMode("view"); reload(); onChanged();
    } catch (e: any) { setErr(e); }
  };
  const approve = async () => {
    setErr(null);
    try { await api.post(`/api/models/${id}/approve`, { expected_revision: m.revision_no, reason }); toast(`Approved revision ${m.revision_no}`); setMode("view"); reload(); onChanged(); }
    catch (e: any) { setErr(e); }
  };
  const refresh = async () => {
    try { const r = await api.post<any>(`/api/models/${id}/refresh`); toast(r.changed ? `Regenerated: revision ${r.revision_no}` : "Already up to date with the project"); reload(); onChanged(); }
    catch (e: any) { toast(e.message, "error"); }
  };
  const lastApproval = m.approvals?.[0];
  return (
    <div className="model-editor">
      <div className="model-head">
        <div className="row gap wrap">
          <Id>{m.stable_id}</Id><b className="model-title">{m.title}</b>
          <span className="pill pill-soft">{m.kind_label}</span>
          <span className="pill">{a.origin === "generated" ? "generated" : a.origin === "imported" ? `imported ${a.format?.replace("_", " ")}` : `authored ${a.format?.replace("_", " ")}`}</span>
          <span className={`pill ${STATUS_PILL[m.status_label] || ""}`}>{statusLabel(m.status_label)}</span>
          <span className="muted small">revision {m.revision_no} · {ago(m.updated_at)}</span>
        </div>
        <div className="muted small model-prov">
          {a.provenance || "No provenance recorded."}{a.source_file ? <> · original file <code>{a.source_file}</code></> : null}
          {lastApproval && <> · approved r{lastApproval.revision_no} by {lastApproval.approved_by_handle || lastApproval.approved_by} ({lastApproval.reason}) <span className="pill">local identity, not organisational sign-off</span></>}
        </div>
        {(m.describes?.length > 0 || m.dependencies?.length > 0) && (
          <div className="small">{m.describes?.length > 0 && <>Describes {m.describes.map((d: any) => <Id key={d.stable_id}>{d.stable_id}</Id>)} </>}
            {m.dependencies?.length > 0 && <>Depends on {m.dependencies.map((d: any) => <Id key={d.stable_id}>{d.stable_id}</Id>)}</>}</div>
        )}
        <div className="row gap wrap model-actions">
          <div className="tabs inline" role="tablist">
            {Object.keys(m.perspectives).map((k) => <button key={k} role="tab" aria-selected={k === pv && mode === "view"} className={`tab ${k === pv && mode === "view" ? "active" : ""}`} onClick={() => { setPv(k); setMode("view"); }}>{k.replace("_", " ")}</button>)}
          </div>
          <span className="grow" />
          {m.editable.source && <button className={`btn btn-sm ${mode === "source" ? "on" : ""}`} onClick={() => { setText(a.source_text || ""); setReason(""); setErr(null); setMode("source"); }}>Edit source</button>}
          {m.editable.structure && <button className={`btn btn-sm ${mode === "structure" ? "on" : ""}`} onClick={() => { setText(JSON.stringify(a.structure, null, 2)); setReason(""); setErr(null); setMode("structure"); }}>Edit structure</button>}
          {m.editable.refresh && <button className="btn btn-sm" onClick={refresh} title="Rebuild from the project's current objects. A new revision only if something changed.">Regenerate</button>}
          <button className="btn btn-sm" onClick={async () => download(`${m.stable_id}.model.json`, JSON.stringify(await api.get(`/api/models/${id}/export?perspective=agent`), null, 2), "application/json")} title="explorer.model/v1: the approved revision, as agents receive it">Agent JSON</button>
          {m.original_source && <button className="btn btn-sm" onClick={() => download(a.source_file || `${m.stable_id}.txt`, m.original_source, "text/plain")}>Original file</button>}
          {m.status_label !== "approved" && <button className={`btn btn-sm ${mode === "approve" ? "on" : ""}`} onClick={() => { setReason(""); setErr(null); setMode("approve"); }}>Approve…</button>}
        </div>
      </div>
      {err && <div className="pad-sm"><ErrorBox error={err} /></div>}
      {mode === "view" && pv && <div className="model-body"><Perspective key={pv + m.revision_no} m={m} pv={pv} onLayout={async (positions) => {
        try { await api.put(`/api/models/${id}/layout`, { perspective: pv, positions }); toast("Layout saved"); reload(); } catch (e: any) { toast(e.message, "error"); }
      }} /></div>}
      {(mode === "source" || mode === "structure") && (
        <div className="model-body pad-sm col gap">
          <p className="muted small">{mode === "source"
            ? `Edit the ${a.format?.replace("_", " ")} source. It is parsed on save; an error names the line. Revision 1 keeps the original file unchanged.`
            : "Edit the structure as JSON (nodes, edges, groups). The source text is regenerated from it on save."}</p>
          <textarea className="code-edit" value={text} onChange={(e) => setText(e.target.value)} spellCheck={false} aria-label="Model text" />
          <div className="row gap"><input className="grow" placeholder="Why this change? (kept in the revision history)" value={reason} onChange={(e) => setReason(e.target.value)} />
            <button className="btn btn-primary" onClick={() => save(mode)}>Save revision</button><button className="btn" onClick={() => setMode("view")}>Cancel</button></div>
        </div>
      )}
      {mode === "approve" && (
        <div className="model-body pad-sm col gap">
          <p>Approve <b>revision {m.revision_no}</b>. Agents will receive exactly this revision until another one is approved. If the model changes first, approval is refused and you review again.</p>
          <p className="muted small">The local identity selector has no real authentication: this approval is recorded as a local, simulated sign-off, not organisational approval.</p>
          <div className="row gap"><input className="grow" placeholder="What did you check?" value={reason} onChange={(e) => setReason(e.target.value)} />
            <button className="btn btn-primary" disabled={!reason.trim()} onClick={approve}>Approve revision {m.revision_no}</button><button className="btn" onClick={() => setMode("view")}>Cancel</button></div>
        </div>
      )}
    </div>
  );
}

// ---------------------------------------------------------------- new model

function NewModel({ pid, kinds, onCreated, onClose }: { pid: string; kinds: any[]; onCreated: (id: string) => void; onClose: () => void }) {
  const { toast } = useApp();
  const [how, setHow] = useState<"generate" | "import">("generate");
  const [kind, setKind] = useState("er");
  const [title, setTitle] = useState("");
  const [text, setText] = useState("");
  const [file, setFile] = useState("");
  const [err, setErr] = useState<any>(null);
  const genKinds = kinds.filter((k) => k.formats.includes("generated"));
  const go = async () => {
    setErr(null);
    try {
      const m = how === "generate"
        ? await api.post<any>(`/api/projects/${pid}/models`, { kind, title: title || `${kinds.find((k) => k.key === kind)?.label}`, origin: "generated" })
        : await api.post<any>(`/api/projects/${pid}/models/import`, { text, filename: file, title: title || file || undefined });
      toast(`Created ${m.stable_id}`); onCreated(m.id);
    } catch (e: any) { setErr(e); }
  };
  return (
    <div className="new-model">
      <div className="tabs inline"><button className={`tab ${how === "generate" ? "active" : ""}`} onClick={() => setHow("generate")}>Generate from project</button>
        <button className={`tab ${how === "import" ? "active" : ""}`} onClick={() => setHow("import")}>Import or paste a file</button></div>
      {how === "generate" ? (
        <div className="col gap">
          <select value={kind} onChange={(e) => setKind(e.target.value)} aria-label="Model kind">{genKinds.map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}</select>
          <p className="muted small">Built from the objects and links already in this project. Regenerate later to pick up changes.</p>
        </div>
      ) : (
        <div className="col gap">
          <label className="btn btn-sm file-btn">Choose file…<input type="file" accept=".sql,.mmd,.mermaid,.json,.md,.txt" onChange={async (e) => { const f = e.target.files?.[0]; if (f) { setFile(f.name); setText(await f.text()); } }} /></label>
          <textarea className="code-edit short" placeholder={"Paste PostgreSQL DDL, a Mermaid erDiagram or flowchart, n8n workflow JSON, OpenAPI JSON, or a JSON graph."} value={text} onChange={(e) => setText(e.target.value)} spellCheck={false} />
          <p className="muted small">The file is kept verbatim as revision 1. Imported content is treated as data: it is parsed, never executed.</p>
        </div>
      )}
      <input placeholder="Title (optional)" value={title} onChange={(e) => setTitle(e.target.value)} />
      {err && <ErrorBox error={err} />}
      <div className="row gap"><button className="btn btn-primary" onClick={go} disabled={how === "import" && !text.trim()}>Create model</button><button className="btn" onClick={onClose}>Cancel</button></div>
    </div>
  );
}

// ---------------------------------------------------------------- project view

export function ModelsView() {
  const P = useProject();
  const sel = P.params.get("model");
  const list = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/models`), [P.project.id]);
  const cat = useAsync(() => api.get<any>(`/api/library`), []);
  const [creating, setCreating] = useState(false);
  const open = (id: string | null) => navigate(href(P.project.id, "models", id ? { model: id } : {}), true);
  if (list.error) return <div className="pad"><ErrorBox error={list.error} onRetry={list.reload} /></div>;
  const models: any[] = list.data?.models || [];
  const canWrite = P.project.role !== "viewer";
  return (
    <div className="models-view">
      <aside className="models-list" aria-label="Models in this project">
        <div className="row gap pad-sm"><b className="grow">Models</b>{canWrite && <button className="btn btn-sm" onClick={() => setCreating(true)}>New</button>}
          <a className="btn btn-sm btn-ghost" href="#/library" title="All models across your workspaces">Library →</a></div>
        {!list.data ? <Loading /> : !models.length && !creating ? (
          <Empty title="No models yet.">Generate an ER diagram, process flow or architecture view from this project, or import a SQL, Mermaid, n8n or OpenAPI file.</Empty>
        ) : models.map((m) => (
          <button key={m.id} className={`model-row ${sel === m.id ? "active" : ""}`} onClick={() => open(m.id)}>
            <div className="row gap"><Id>{m.stable_id}</Id><span className="grow ellipsis">{m.title}</span></div>
            <div className="row gap small muted"><span>{m.kind_label}</span><span className={`pill ${STATUS_PILL[m.status] || ""}`}>{statusLabel(m.status)}</span><span>r{m.revision_no}</span></div>
          </button>
        ))}
      </aside>
      <div className="models-main">
        {creating ? <NewModel pid={P.project.id} kinds={cat.data?.kinds || []} onClose={() => setCreating(false)} onCreated={(id) => { setCreating(false); list.reload(); open(id); }} />
          : sel ? <ModelEditor key={sel} id={sel} onChanged={list.reload} />
            : <Empty title="Select a model">Each model is one structure with several perspectives: a diagram, a table, source text and machine-readable exports.</Empty>}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- portfolio catalogue

export function LibraryPage() {
  const [kind, setKind] = useState("");
  const [q, setQ] = useState("");
  const [approved, setApproved] = useState(false);
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/library?${new URLSearchParams({ ...(kind ? { kind } : {}), ...(q ? { q } : {}), ...(approved ? { approved_only: "true" } : {}) })}`), [kind, q, approved]);
  useEffect(() => {
    const c = document.getElementById("crumbs");
    if (c) c.textContent = "Model library";
    return () => { if (c) c.textContent = ""; };
  }, []);
  if (error) return <div className="page"><ErrorBox error={error} onRetry={reload} /></div>;
  const models: any[] = (data?.models || []).filter((m: any) => !m.snapshot);
  const kinds: any[] = data?.kinds || [];
  const snaps: any[] = (data?.models || []).filter((m: any) => m.snapshot);
  return (
    <div className="page library">
      <h1>Model library</h1>
      <p className="lede">Every diagram, schema, taxonomy, ontology, API contract and workflow across the projects you can open. Agents read approved revisions through <code>/api/agent/models</code>.</p>
      <div className="row gap wrap lib-filters">
        <input placeholder="Search title or ID" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Search models" />
        <select value={kind} onChange={(e) => setKind(e.target.value)} aria-label="Kind"><option value="">All kinds</option>{kinds.map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}</select>
        <label className="row gap small"><input type="checkbox" checked={approved} onChange={(e) => setApproved(e.target.checked)} /> Approved only</label>
      </div>
      {!data ? <Loading /> : !models.length ? <Empty title={q || kind || approved ? "No models match." : "No models yet."}>Open a project and choose Models to generate or import one.</Empty> : (
        <div className="table-wrap">
          <table className="grid">
            <thead><tr><th>Model</th><th>Kind</th><th>Project</th><th>Origin</th><th>Status</th><th>Size</th><th>Requirements</th><th>Updated</th></tr></thead>
            <tbody>{models.map((m) => (
              <tr key={m.id} className="clickable" onClick={() => navigate(href(m.project_id, "models", { model: m.id }))}>
                <td><Id>{m.stable_id}</Id> {m.title}</td><td>{m.kind_label}</td><td>{m.project_key} <span className="muted small">{m.workspace_name}</span></td>
                <td className="small">{m.origin}{m.format && m.format !== "generated" ? ` · ${m.format.replace("_", " ")}` : ""}</td>
                <td><span className={`pill ${STATUS_PILL[m.status] || ""}`}>{statusLabel(m.status)}</span>{m.approved_revision ? <span className="muted small"> r{m.approved_revision}</span> : null}</td>
                <td className="small">{m.nodes} elements · {m.edges} links</td>
                <td className="small">{(m.requirements || []).join(", ")}</td><td className="small muted">{ago(m.updated_at)}</td>
              </tr>))}</tbody>
          </table>
        </div>
      )}
      {snaps.length > 0 && (
        <section className="space">
          <h2>Schema catalogue snapshots</h2>
          <p className="muted small">Read-only metadata captured from connected databases; generate a PostgreSQL schema model from one inside its project.</p>
          <ul>{snaps.map((s: any) => <li key={s.id} className="small">{s.title} · {s.workspace_name} · {s.status} · {ago(s.updated_at)}</li>)}</ul>
        </section>
      )}
    </div>
  );
}
