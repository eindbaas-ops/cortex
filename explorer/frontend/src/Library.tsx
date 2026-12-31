// Model Library: a portfolio catalogue of models, and per project a model editor with several perspectives on one structure.
import React, { memo, useEffect, useState } from "react";
import { ReactFlow, ReactFlowProvider, Background, Controls, Handle, Position, MarkerType, type Node, type Edge } from "@xyflow/react";
import "@xyflow/react/dist/style.css";
import { api, ApiError } from "./api";
import { useProject } from "./Project";
import { MermaidDiagram } from "./MermaidDiagram";
import { autoLayout, commonLabel, groupBoxes } from "./layout";
import { ModelCanvas } from "./ModelCanvas";
import { ModelDetails, ModelHistory } from "./ModelPanels";
import { ago, download, Empty, ErrorBox, href, Id, Loading, navigate, useApp, useAsync } from "./util";

type St = { nodes: { id: string; kind: string; label: string; attrs: any; group?: string }[]; edges: { id: string; source: string; target: string; kind: string; label: string; attrs: any }[]; groups: { id: string; label: string }[] };

const STATUS_PILL: Record<string, string> = { approved: "pill-ok", "changed since approval": "pill-warn", draft: "" };
export const statusLabel = (s: string) => ({ approved: "approved", changed_since_approval: "changed since approval", draft: "draft" } as any)[s] || s;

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

const GroupBox = memo(({ data }: any) => <div className="mgroup"><div className="mgroup-label">{data.label}</div></div>);
const NODE_TYPES = { m: ModelNode, g: GroupBox };

function Diagram({ st, positions, dir, onMove }: { st: St; positions: Record<string, { x: number; y: number }>; dir: "TB" | "LR"; onMove: (id: string, x: number, y: number) => void }) {
  const common = commonLabel(st);
  const nodes: Node[] = st.nodes.map((n) => ({ id: n.id, type: "m", position: positions[n.id] || { x: 0, y: 0 }, data: { ...n, dir } }));
  const edges: Edge[] = st.edges.map((e) => ({
    id: e.id, source: e.source, target: e.target, label: common ? undefined : e.label || undefined, markerEnd: { type: MarkerType.ArrowClosed, width: 16, height: 16 },
    style: e.attrs?.style === "dotted" ? { strokeDasharray: "4 3" } : undefined, labelBgPadding: [4, 2], labelStyle: { fontSize: 11 },
  }));
  const boxes = groupBoxes(st, positions);
  const [ns, setNs] = useState(nodes);
  useEffect(() => setNs(nodes), [st, positions, dir]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <ReactFlow nodes={[...boxes, ...ns]} edges={edges} nodeTypes={NODE_TYPES} fitView fitViewOptions={{ maxZoom: 1.2 }} minZoom={0.1} proOptions={{ hideAttribution: true }}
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
  const saved = m.layouts?.[pv] || m.layouts?.diagram || (st as any).attrs?.layout; // the last one is the arrangement from the imported file
  const [pos, setPos] = useState<Record<string, { x: number; y: number }>>(() => ({ ...autoLayout(st, dir), ...(saved || {}) }));
  const [dirty, setDirty] = useState(false);
  useEffect(() => { setPos({ ...autoLayout(st, dir), ...(saved || {}) }); setDirty(false); }, [m.revision_no, pv]); // eslint-disable-line react-hooks/exhaustive-deps
  if (!data) return <Empty title="Not available" />;
  if (data.error) return <ErrorBox error={{ message: data.error }} />;
  if (pv === "diagram") {
    return (
      <div className="persp-diagram">
        <div className="toolbar">
          <span className="muted small">{commonLabel(st) ? <>Every arrow means “{commonLabel(st)}”. </> : null}Drag to arrange. The content does not change.</span>
          <span className="grow" />
          <button className="btn btn-sm" onClick={() => { setPos(autoLayout(st, dir)); setDirty(true); }}>Automatic layout</button>
          {m.can_edit && <button className="btn btn-sm btn-primary" disabled={!dirty} onClick={() => { onLayout(pos); setDirty(false); }}>Save layout</button>}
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
        <button className="btn btn-sm" onClick={() => download(`${m.stable_id}.${({ sql: "sql", mermaid: "mmd", turtle: "ttl", json: "json", n8n_json: "json", openapi_json: "json", openapi_yaml: "yaml", json_schema: "json" } as any)[data.format] || "txt"}`, data.text, "text/plain")}>Download</button></div>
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

function ModelEditor({ id, onChanged, onOpen }: { id: string; onChanged: () => void; onOpen: (id: string) => void }) {
  const { toast } = useApp();
  const { data: m, error, reload } = useAsync(() => api.get<any>(`/api/models/${id}`), [id]);
  const [pv, setPv] = useState<string>("");
  const [mode, setMode] = useState<"view" | "draw" | "source" | "structure" | "approve" | "details" | "history">("view");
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
  const st = a.structure;
  const dir: "TB" | "LR" = st?.attrs?.direction === "LR" ? "LR" : "TB";
  const drawing = async (next: any, positions: any, why: string) => {
    const same = JSON.stringify(next) === JSON.stringify(st);
    if (!same) await api.put(`/api/models/${id}/structure`, { expected_version: m.lock_version, structure: next, reason: why || "Edited on the canvas" });
    await api.put(`/api/models/${id}/layout`, { perspective: "diagram", positions });
    toast(same ? "Layout saved" : `Saved ${m.stable_id} as a new revision`); setPv("diagram"); setMode("view"); reload(); onChanged();
  };
  const copy = async () => {
    try { const c = await api.post<any>(`/api/models/${id}/editable-copy`); toast(`${c.stable_id} is a copy you can draw on`); onChanged(); onOpen(c.id); }
    catch (e: any) { toast(e.message, "error"); }
  };
  const uses = (m.dependencies || []).filter((d: any) => d.direction === "out");
  return (
    <div className="model-editor">
      <div className="model-head">
        <div className="row gap wrap">
          <Id>{m.stable_id}</Id><b className="model-title">{m.title}</b>
          <span className="pill pill-soft">{m.kind_label}</span>
          <span className="pill">{a.origin === "generated" ? "generated" : `${a.origin} ${m.format_label}`}</span>
          <span className={`pill ${STATUS_PILL[statusLabel(m.status_label)] || ""}`}>{statusLabel(m.status_label)}</span>
          <span className="muted small">revision {m.revision_no} · {ago(m.updated_at)} · {m.owner_label ? `owner ${m.owner_label}` : "no owner"}</span>
        </div>
        <div className="muted small model-prov">
          {a.provenance || "No provenance recorded."}{a.source_file ? <> · original file <code>{a.source_file}</code></> : null}
          {lastApproval && <> · approved r{lastApproval.revision_no} by {lastApproval.approved_by_handle || lastApproval.approved_by} ({lastApproval.reason}) <span className="pill">local identity, not organisational sign-off</span></>}
        </div>
        {(m.describes?.length > 0 || uses.length > 0) && (
          <div className="small">{m.describes?.length > 0 && <>Describes {m.describes.map((d: any) => <Id key={d.id}>{d.other_stable_id}</Id>)} </>}
            {uses.length > 0 && <>Depends on {uses.map((d: any) => <span key={d.id}><Id>{d.other_stable_id}</Id>{d.changed_since && <span className="pill pill-warn">changed after this model</span>} </span>)}</>}</div>
        )}
        {st?.attrs?.skipped > 0 && <div className="notice small">{st.attrs.skipped} item{st.attrs.skipped === 1 ? "" : "s"} in the file {st.attrs.skipped === 1 ? "was" : "were"} not read ({st.attrs.skipped_note || "connections with a missing end"}). The original file is kept.</div>}
        <div className="row gap wrap model-actions">
          <div className="tabs inline" role="tablist">
            {Object.keys(m.perspectives).map((k) => <button key={k} role="tab" aria-selected={k === pv && mode === "view"} className={`tab ${k === pv && mode === "view" ? "active" : ""}`} onClick={() => { setPv(k); setMode("view"); }}>{k.replace("_", " ")}</button>)}
          </div>
          <span className="grow" />
          {m.can_edit && m.editable.structure && <button className={`btn btn-sm ${mode === "draw" ? "on" : "btn-primary"}`} onClick={() => { setErr(null); setMode("draw"); }}>Draw</button>}
          {m.can_edit && m.editable_copy && !["traceability", "n8n_workflow", "api_contract", "data_schema"].includes(m.kind) && <button className="btn btn-sm" onClick={copy} title="A separate model with the same content that you can draw on. This one stays as it is.">Editable copy</button>}
          <button className={`btn btn-sm ${mode === "details" ? "on" : ""}`} onClick={() => setMode("details")}>Details</button>
          <button className={`btn btn-sm ${mode === "history" ? "on" : ""}`} onClick={() => setMode("history")}>History</button>
          {m.can_edit && m.editable.source && <button className={`btn btn-sm ${mode === "source" ? "on" : ""}`} onClick={() => { setText(a.source_text || ""); setReason(""); setErr(null); setMode("source"); }}>Edit source</button>}
          {m.can_edit && m.editable.structure && <button className={`btn btn-sm ${mode === "structure" ? "on" : ""}`} onClick={() => { setText(JSON.stringify(a.structure, null, 2)); setReason(""); setErr(null); setMode("structure"); }}>Edit structure</button>}
          {m.can_edit && m.editable.refresh && <button className="btn btn-sm" onClick={refresh} title="Rebuild from the project's current objects. A new revision only if something changed.">Regenerate</button>}
          {lastApproval && <button className="btn btn-sm" onClick={async () => download(`${m.stable_id}.model.json`, JSON.stringify(await api.get(`/api/models/${id}/export?perspective=agent`), null, 2), "application/json")} title="explorer.model/v1: the approved revision, as agents receive it">Agent JSON</button>}
          {m.original_source && <button className="btn btn-sm" onClick={() => download(a.source_file || `${m.stable_id}.txt`, m.original_source, "text/plain")}>Original file</button>}
          {m.can_approve && m.status_label !== "approved" && <button className={`btn btn-sm ${mode === "approve" ? "on" : ""}`} onClick={() => { setReason(""); setErr(null); setMode("approve"); }}>Approve…</button>}
        </div>
      </div>
      {err && <div className="pad-sm"><ErrorBox error={err} /></div>}
      {mode === "view" && pv && <div className="model-body"><Perspective key={pv + m.revision_no} m={m} pv={pv} onLayout={async (positions) => {
        try { await api.put(`/api/models/${id}/layout`, { perspective: pv, positions }); toast("Layout saved"); reload(); } catch (e: any) { toast(e.message, "error"); }
      }} /></div>}
      {mode === "draw" && <ModelCanvas key={m.revision_no} initial={st} format={a.format} dir={dir} nodeTypes={NODE_TYPES}
        positions={{ ...autoLayout(st, dir), ...(m.layouts?.diagram || st.attrs?.layout || {}) }} onSave={drawing} onClose={() => setMode("view")} />}
      {mode === "details" && <ModelDetails key={m.lock_version} m={m} onChanged={() => { reload(); onChanged(); }} />}
      {mode === "history" && <ModelHistory m={m} />}
      {(mode === "source" || mode === "structure") && (
        <div className="model-body pad-sm col gap">
          <p className="muted small">{mode === "source"
            ? `Edit the ${m.format_label} source. It is parsed on save; an error names the line. Revision 1 keeps the original file unchanged.`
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

// a small valid start for each kind that can be drawn here
const BLANK: Record<string, [string, string]> = {
  er: ["mermaid_er", "erDiagram\n  FIRST {\n    int id PK\n  }\n"], pg_schema: ["sql_ddl", "create table first_table (\n  id bigint primary key\n);\n"],
  process: ["mermaid_flow", "flowchart TD\n  n1([\"Start\"])\n  n2[\"First step\"]\n  n1 --> n2\n"], decision_tree: ["mermaid_flow", "flowchart TD\n  n1{\"First question?\"}\n  n2[\"Outcome\"]\n  n1 -->|yes| n2\n"],
  architecture: ["mermaid_flow", "flowchart LR\n  n1[\"Service\"]\n  n2[(\"Database\")]\n  n1 --> n2\n"], agent_workflow: ["mermaid_flow", "flowchart TD\n  n1([\"Request\"])\n  n2[\"Agent\"]\n  n1 --> n2\n"],
  strategy_map: ["mermaid_flow", "flowchart TD\n  n1[\"Objective\"]\n"],
  ontology: ["json_graph", JSON.stringify({ nodes: [{ id: "n1", kind: "class", label: "First class", attrs: {} }], edges: [], groups: [] }, null, 2)],
  taxonomy: ["json_graph", JSON.stringify({ nodes: [{ id: "n1", kind: "concept", label: "Top concept", attrs: {} }], edges: [], groups: [] }, null, 2)],
  capability_map: ["json_graph", JSON.stringify({ nodes: [{ id: "n1", kind: "capability", label: "First capability", attrs: {} }], edges: [], groups: [] }, null, 2)],
};

function NewModel({ pid, kinds, formats, info, onCreated, onAll, onClose }: { pid: string; kinds: any[]; formats: Record<string, string>; info: any; onCreated: (id: string) => void; onAll: () => void; onClose: () => void }) {
  const { toast } = useApp();
  const gens: any[] = info?.generators || [];
  const usable = gens.filter((g) => g.applies);
  const [how, setHow] = useState<"generate" | "blank" | "import">(usable.length ? "generate" : "blank");
  const [kind, setKind] = useState("process");
  const [as, setAs] = useState("");
  const [flow, setFlow] = useState("");
  const [title, setTitle] = useState("");
  const [text, setText] = useState("");
  const [file, setFile] = useState("");
  const [err, setErr] = useState<any>(null);
  const [busy, setBusy] = useState(false);
  const run = async (f: () => Promise<void>) => { setErr(null); setBusy(true); try { await f(); } catch (e: any) { setErr(e); } finally { setBusy(false); } };
  const made = (m: any) => { toast(`Created ${m.stable_id} as a draft`); onCreated(m.id); };
  const gen = (k: any, generator?: any, name?: string) => run(async () => made(await api.post<any>(`/api/projects/${pid}/models`, { kind: k.kind, title: title || name || k.label, origin: "generated", generator })));
  const missing = usable.filter((g) => !g.exists && g.own);
  const tab = (k: typeof how, l: string) => <button role="tab" aria-selected={how === k} className={`tab ${how === k ? "active" : ""}`} onClick={() => { setHow(k); setErr(null); }}>{l}</button>;
  return (
    <div className="new-model">
      <div className="tabs inline" role="tablist">{tab("generate", "From this project")}{tab("blank", "Draw a new one")}{tab("import", "Import a file")}</div>
      {how === "generate" && (
        <div className="col gap">
          <p className="muted small">Built from the records already in this project. Regenerate later to pick up changes. Everything starts as a draft.</p>
          {!usable.length ? <Empty title="Nothing to build from yet.">{gens[0]?.reason}</Empty> : (
            <ul className="plain gen-list">{usable.map((g) => <li key={g.kind} className="row gap"><div className="grow"><b>{g.label}</b> <span className="muted small">{g.from} · {g.nodes} elements, {g.edges} links{!g.own && " · from a database snapshot elsewhere in this workspace"}</span></div>
              {g.exists ? <span className="pill">exists</span> : <button className="btn btn-sm" disabled={busy} onClick={() => gen(g)}>Create</button>}</li>)}</ul>)}
          {missing.length > 1 && <div><button className="btn btn-primary" disabled={busy} onClick={() => run(async () => { const r = await api.post<any>(`/api/projects/${pid}/models/generate-missing`); toast(`Created ${r.created.length} drafts`); onAll(); })}>Create all {missing.length}</button></div>}
          {info?.flows?.length > 0 && <div className="row gap"><select value={flow} onChange={(e) => setFlow(e.target.value)} aria-label="One flow, step by step" className="grow"><option value="">One flow, step by step…</option>{info.flows.map((f: any) => <option key={f.id} value={f.id}>{f.id} {f.title} ({f.steps} steps){f.exists ? " · exists" : ""}</option>)}</select>
            <button className="btn btn-sm" disabled={!flow || busy} onClick={() => gen({ kind: "process" }, { flow }, info.flows.find((f: any) => f.id === flow)?.title)}>Create</button></div>}
          {gens.some((g) => !g.applies) && <details className="small"><summary>Not possible in this project</summary><ul>{gens.filter((g) => !g.applies).map((g) => <li key={g.kind}><b>{g.label}</b>: {g.reason}</li>)}</ul></details>}
        </div>)}
      {how === "blank" && (
        <div className="col gap">
          <select value={kind} onChange={(e) => setKind(e.target.value)} aria-label="Kind of model">{kinds.filter((k) => BLANK[k.key]).map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}</select>
          <input placeholder="Title" value={title} onChange={(e) => setTitle(e.target.value)} aria-label="Title" />
          <div><button className="btn btn-primary" disabled={!title.trim() || busy} onClick={() => run(async () => made(await api.post<any>(`/api/projects/${pid}/models`, { kind, title, origin: "authored", format: BLANK[kind][0], source_text: BLANK[kind][1] })))}>Create and open</button></div>
        </div>)}
      {how === "import" && (
        <div className="col gap">
          <div className="row gap"><label className="btn btn-sm file-btn">Choose file…<input type="file" accept=".sql,.mmd,.mermaid,.json,.md,.txt,.drawio,.xml,.bpmn,.puml,.plantuml,.ttl,.yaml,.yml" onChange={async (e) => { const f = e.target.files?.[0]; if (f) { setFile(f.name); setText(await f.text()); } }} /></label>{file && <span className="small">{file}</span>}</div>
          <textarea className="code-edit short" placeholder={`Or paste the text. Read here: ${Object.entries(formats).filter(([k]) => k !== "generated").map(([, l]) => l).join(", ")}.`} value={text} onChange={(e) => setText(e.target.value)} spellCheck={false} aria-label="File text" />
          <div className="row gap wrap"><input className="grow" placeholder="Title (optional)" value={title} onChange={(e) => setTitle(e.target.value)} aria-label="Title" />
            <select value={as} onChange={(e) => setAs(e.target.value)} aria-label="Import as"><option value="">Choose the kind for me</option>{kinds.filter((k) => k.formats.some((f: string) => f !== "generated")).map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}</select></div>
          <p className="muted small">The file is kept exactly as it is in revision 1. It is read, never run.</p>
          <div><button className="btn btn-primary" disabled={!text.trim() || busy} onClick={() => run(async () => made(await api.post<any>(`/api/projects/${pid}/models/import`, { text, filename: file, title: title || file || undefined, kind: as || undefined })))}>Import</button></div>
        </div>)}
      {err && <ErrorBox error={err} />}
      <div><button className="btn" onClick={onClose}>Cancel</button></div>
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
            <div className="row gap small muted"><span>{m.kind_label}</span><span className={`pill ${STATUS_PILL[statusLabel(m.status)] || ""}`}>{statusLabel(m.status)}</span><span>r{m.revision_no}</span></div>
          </button>
        ))}
      </aside>
      <div className="models-main">
        {creating ? <NewModel pid={P.project.id} kinds={cat.data?.kinds || []} formats={cat.data?.formats || {}} info={list.data} onAll={() => { setCreating(false); list.reload(); }} onClose={() => setCreating(false)} onCreated={(id) => { setCreating(false); list.reload(); open(id); }} />
          : sel ? <ModelEditor key={sel} id={sel} onChanged={list.reload} onOpen={open} />
            : <Empty title="Select a model">Each model is one structure with several perspectives: a diagram, a table, source text and machine-readable exports.</Empty>}
      </div>
    </div>
  );
}

// ---------------------------------------------------------------- portfolio catalogue

export function LibraryPage() {
  const [f, setF] = useState({ q: "", category: "", kind: "", project: "", owner: "", state: "" });
  const [tab, setTab] = useState<"models" | "coverage">("models");
  const { data, error, reload } = useAsync(() => api.get<any>("/api/library"), []);
  const cov = useAsync(() => api.get<any>("/api/library/coverage"), []);
  useEffect(() => {
    const c = document.getElementById("crumbs");
    if (c) c.textContent = "Model library";
    return () => { if (c) c.textContent = ""; };
  }, []);
  if (error) return <div className="page"><ErrorBox error={error} onRetry={reload} /></div>;
  const all: any[] = (data?.models || []).filter((m: any) => !m.snapshot);
  const snaps: any[] = (data?.models || []).filter((m: any) => m.snapshot);
  const cats: Record<string, string> = data?.categories || {};
  const uniq = (k: string) => [...new Set(all.map((m) => m[k]).filter(Boolean))].sort() as string[];
  const models = all.filter((m) => (!f.q || `${m.title} ${m.stable_id} ${m.kind_label} ${m.source_file}`.toLowerCase().includes(f.q.toLowerCase())) && (!f.category || m.category === f.category) && (!f.kind || m.kind === f.kind)
    && (!f.project || m.project_id === f.project) && (!f.owner || (f.owner === "-" ? !m.owner : m.owner === f.owner))
    && (!f.state || (f.state === "stale" ? m.dependency_changed?.length > 0 : f.state === "available" ? !!m.approved_revision : m.status === f.state)));
  const projects = [...new Map(all.map((m) => [m.project_id, m.project_key])).entries()].sort((a, b) => a[1].localeCompare(b[1]));
  const sel = (k: keyof typeof f, label: string, opts: [string, string][]) => <select value={f[k]} onChange={(e) => setF({ ...f, [k]: e.target.value })} aria-label={label}><option value="">{label}</option>{opts.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>;
  const filtered = Object.values(f).some(Boolean);
  return (
    <div className="page library">
      <h1>Model library</h1>
      <p className="lede">Every diagram, schema, taxonomy, ontology, API contract and workflow across your projects.</p>
      <div className="tabs inline space" role="tablist">
        <button role="tab" aria-selected={tab === "models"} className={`tab ${tab === "models" ? "active" : ""}`} onClick={() => setTab("models")}>Models ({all.length})</button>
        <button role="tab" aria-selected={tab === "coverage"} className={`tab ${tab === "coverage" ? "active" : ""}`} onClick={() => setTab("coverage")}>Coverage by project</button></div>
      {tab === "models" && <>
        <div className="row gap wrap lib-filters">
          <input placeholder="Search title, ID or file" value={f.q} onChange={(e) => setF({ ...f, q: e.target.value })} aria-label="Search models" />
          {sel("category", "All categories", Object.entries(cats))}
          {sel("kind", "All kinds", (data?.kinds || []).filter((k: any) => all.some((m) => m.kind === k.key)).map((k: any) => [k.key, k.label]))}
          {sel("project", "All projects", projects)}
          {sel("owner", "All owners", [["-", "No owner"], ...uniq("owner").map((o) => [o, o] as [string, string])])}
          {sel("state", "Any state", [["draft", "Draft"], ["approved", "Approved"], ["changed_since_approval", "Changed since approval"], ["available", "Available to agents"], ["stale", "A dependency changed"]])}
          {filtered && <button className="btn btn-sm btn-ghost" onClick={() => setF({ q: "", category: "", kind: "", project: "", owner: "", state: "" })}>Clear</button>}
        </div>
        {!data ? <Loading /> : !models.length ? <Empty title={filtered ? "No models match." : "No models yet."}>{filtered ? "Clear a filter to see more." : "See Coverage by project, open one and choose New."}</Empty> : (
          <div className="table-wrap">
            <table className="grid">
              <thead><tr><th>Model</th><th>Kind</th><th>Project</th><th>Owner</th><th>Origin</th><th>Status</th><th>Size</th><th>Requirements</th><th>Updated</th></tr></thead>
              <tbody>{models.map((m) => (
                <tr key={m.id}>
                  <td><Id>{m.stable_id}</Id> <a href={href(m.project_id, "models", { model: m.id })}>{m.title}</a></td><td>{m.kind_label}<div className="muted small">{cats[m.category]}</div></td><td>{m.project_key}<div className="muted small">{m.workspace_name}</div></td>
                  <td className="small">{m.owner || <span className="muted">none</span>}</td>
                  <td className="small">{m.origin}{m.format && m.format !== "generated" ? ` · ${m.format_label}` : ""}{m.source_file && <div className="muted ellipsis">{m.source_file}</div>}</td>
                  <td><span className={`pill ${STATUS_PILL[statusLabel(m.status)] || ""}`}>{statusLabel(m.status)}</span>{m.approved_revision ? <span className="muted small"> r{m.approved_revision}</span> : null}
                    {m.dependency_changed?.length > 0 && <div><span className="pill pill-warn">{m.dependency_changed.join(", ")} changed</span></div>}</td>
                  <td className="small">{m.nodes} elements · {m.edges} links</td>
                  <td className="small">{(m.requirements || []).join(", ")}</td><td className="small muted">{ago(m.updated_at)}</td>
                </tr>))}</tbody>
            </table>
          </div>)}
        {snaps.length > 0 && (
          <section className="space">
            <h2>Schema catalogue snapshots</h2>
            <p className="muted small">Read-only metadata captured from connected databases. Generate a PostgreSQL schema model from one inside its project.</p>
            <ul>{snaps.map((s: any) => <li key={s.id} className="small">{s.title} · {s.workspace_name} · {s.status} · {ago(s.updated_at)}</li>)}</ul>
          </section>)}
        <p className="muted small space">Software agents read approved revisions only, through <code>/api/agent/models</code> or the MCP server.</p>
      </>}
      {tab === "coverage" && (cov.error ? <ErrorBox error={cov.error} /> : !cov.data ? <Loading /> : (
        <div className="table-wrap space">
          <table className="grid"><thead><tr><th>Project</th>{Object.values(cats).map((c) => <th key={c}>{c}</th>)}<th>Approved</th></tr></thead>
            <tbody>{cov.data.projects.map((p: any) => <tr key={p.id}><td><a href={href(p.id, "models")}>{p.key}</a> {p.name}{p.example && <span className="pill pill-example">example</span>}</td>
              {Object.keys(cats).map((c) => <td key={c}>{p.categories[c] || <span className="muted">none</span>}</td>)}<td>{p.approved} of {p.total}</td></tr>)}</tbody></table>
        </div>))}
    </div>
  );
}
