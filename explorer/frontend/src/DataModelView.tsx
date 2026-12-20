import React, { memo, useEffect, useMemo, useState } from "react";
import { ReactFlow, ReactFlowProvider, Background, Controls, Handle, Position, MarkerType, type Node, type Edge, type NodeProps } from "@xyflow/react";
import { api } from "./api";
import { useProject } from "./Project";
import { ago, download, Empty, ErrorBox, Id, Loading, useApp, useAsync, href, navigate } from "./util";

type TableData = { t: any; schema: string; mapped: Record<string, any>; highlight: string | null; onColumn: (c: any) => void };

const TableNode = memo(({ data }: NodeProps<Node<TableData>>) => {
  const { t, schema, mapped, highlight, onColumn } = data;
  const fkCols = new Set(t.foreign_keys.flatMap((f: any) => f.columns));
  const tmap = mapped[t.logical_id];
  return (
    <div className={`er-table ${t.kind !== "table" ? "er-view" : ""}`}>
      <Handle type="target" position={Position.Left} />
      <div className="er-head">
        <span className="muted">{schema}.</span><b>{t.name}</b>
        {t.kind !== "table" && <span className="pill">{t.kind}</span>}
        {tmap && <span className="pill pill-soft" title={tmap.title}>{tmap.stable_id}</span>}
      </div>
      {t.columns.map((c: any) => {
        const m = mapped[c.logical_id];
        return (
          <button key={c.name} className={`er-col ${highlight === c.logical_id ? "hl" : ""} ${m ? "mapped" : ""}`} onClick={(e) => { e.stopPropagation(); onColumn(c); }}>
            <span className="er-keys">{t.primary_key.includes(c.name) ? "PK" : fkCols.has(c.name) ? "FK" : ""}</span>
            <span className="er-name">{c.name}</span>
            <span className="er-type">{c.type}{c.nullable ? "" : " ·nn"}</span>
            {m && <span className="er-map">{m.stable_id}</span>}
          </button>
        );
      })}
      <Handle type="source" position={Position.Right} />
    </div>
  );
});
const nodeTypes = { table: TableNode };

export function DataModelView() {
  const P = useProject();
  const { toast } = useApp();
  const ws = P.project.workspace_id;
  const sources = useAsync(() => api.get<{ sources: any[] }>(`/api/workspaces/${ws}/catalog`), [ws, P.version]);
  const [srcId, setSrcId] = useState<string | null>(null);
  const [snapId, setSnapId] = useState<string | null>(P.params.get("snap"));
  const [tab, setTab] = useState<"diagram" | "dictionary" | "compare">((P.params.get("tab") as any) || "diagram");
  const [busy, setBusy] = useState(false);
  const highlight = P.params.get("col");

  const list = sources.data?.sources || [];
  // choose a source: the one owning the highlighted column, else one with snapshots
  useEffect(() => {
    if (!list.length || srcId) return;
    const byCol = highlight && list.find((s) => highlight.includes(`:${s.database_name}/`) && s.snapshots.length);
    const s = byCol || list.find((x) => x.snapshots.length) || list[0];
    setSrcId(s.id);
  }, [list, srcId, highlight]);
  const src = list.find((s) => s.id === srcId);
  useEffect(() => {
    if (!src) return;
    if (!snapId || !src.snapshots.some((x: any) => x.id === snapId)) setSnapId(src.snapshots.find((x: any) => x.origin === "observed")?.id || src.snapshots[0]?.id || null);
  }, [src, snapId]);
  const snap = useAsync(() => snapId ? api.get<any>(`/api/catalog/snapshots/${snapId}`) : Promise.resolve(null), [snapId, P.version]);

  const inspect = async () => {
    if (!src) return;
    setBusy(true);
    try {
      const s = await api.post<any>(`/api/catalog/sources/${src.id}/inspect`, { label: `inspected ${new Date().toISOString().slice(0, 16).replace("T", " ")}` });
      toast("Read-only inspection saved as a new snapshot"); setSnapId(s.id); sources.reload();
    } catch (e: any) { toast(e.message, "error"); } finally { setBusy(false); }
  };
  const importFile = async (f: File) => {
    try {
      const payload = JSON.parse(await f.text());
      const s = await api.post<any>(`/api/catalog/sources/${src.id}/import?label=${encodeURIComponent(f.name.replace(/\.json$/, ""))}`, payload);
      toast("Snapshot imported"); setSnapId(s.id); sources.reload();
    } catch (e: any) { toast(e.message || "Not valid JSON", "error"); }
  };
  const intended = async () => {
    try {
      const s = await api.post<any>(`/api/catalog/sources/${src.id}/intended`, { label: `intended ${new Date().toISOString().slice(0, 16).replace("T", " ")}`, project_id: P.project.id });
      toast("Intended snapshot built from design objects"); setSnapId(s.id); sources.reload();
    } catch (e: any) { toast(e.message, "error"); }
  };
  const onColumn = (c: any) => {
    const m = snap.data?.design_objects?.[c.logical_id];
    if (m) P.select(m.id);
    else toast(`${c.logical_id} is not linked to a design object yet. Its dependents are unknown.`, "warn");
    navigate(href(P.project.id, "data", { ...(m ? { sel: m.id } : {}), col: c.logical_id, snap: snapId || "", tab }), true);
  };

  if (sources.error) return <div className="pad"><ErrorBox error={sources.error} onRetry={sources.reload} /></div>;
  if (sources.loading && !sources.data) return <div className="pad"><Loading label="Loading catalogue" /></div>;
  if (!list.length) return <div className="pad"><Empty title="No catalogue sources in this workspace.">Configure a read-only PostgreSQL source or import a metadata snapshot.</Empty></div>;

  return (
    <div className="dataview">
      <div className="toolbar">
        <div className="tb-group">
          <select value={srcId || ""} onChange={(e) => { setSrcId(e.target.value); setSnapId(null); }} aria-label="Source">
            {list.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
          </select>
          <select value={snapId || ""} onChange={(e) => setSnapId(e.target.value)} aria-label="Snapshot" disabled={!src?.snapshots.length}>
            {!src?.snapshots.length && <option>No snapshots yet</option>}
            {src?.snapshots.map((x: any) => <option key={x.id} value={x.id}>{x.label} · {x.origin}</option>)}
          </select>
        </div>
        <div className="tabs inline" role="tablist">
          {(["diagram", "dictionary", "compare"] as const).map((k) => <button key={k} role="tab" aria-selected={tab === k} className={`tab ${tab === k ? "active" : ""}`} onClick={() => setTab(k)}>{k === "diagram" ? "ER diagram" : k === "dictionary" ? "Data dictionary" : "Compare snapshots"}</button>)}
        </div>
        <div className="tb-group right">
          {src && src.engine !== "snapshot" && (
            <button className="btn btn-sm" onClick={inspect} disabled={busy || !src.dsn_available} title={src.dsn_available ? "Read pg_catalog in a READ ONLY transaction. No DDL, no row sampling." : `Set ${src.dsn_env} to enable`}>
              {busy ? "Inspecting…" : "Inspect now (read-only)"}</button>
          )}
          <label className="btn btn-sm file-btn">Import snapshot<input type="file" accept="application/json,.json" onChange={(e) => e.target.files?.[0] && importFile(e.target.files[0])} /></label>
          <button className="btn btn-sm" onClick={intended} title="Build an 'intended' snapshot from this project's table and column objects">Intended from design</button>
        </div>
      </div>
      {src && (
        <div className="source-meta small">
          <span className="pill">{src.engine}</span> <b>{src.database_name}</b> · {src.environment} · owning repo: {src.owning_repo || "not recorded"}
          {src.dsn_env && <> · connection: env <code>{src.dsn_env}</code> {src.dsn_available ? "(set)" : "(not set)"}</>}
          <span className="muted"> · {src.description}</span>
        </div>
      )}
      {tab === "compare" ? <Compare src={src} /> : snap.loading && !snap.data ? <Loading /> : snap.error ? <ErrorBox error={snap.error} /> : !snap.data ? (
        <Empty title="No snapshot for this source yet.">{src?.dsn_available ? "Use “Inspect now”." : "Import a metadata snapshot (JSON)."}</Empty>
      ) : (
        <>
          <Coverage snap={snap.data} />
          {tab === "diagram" ? <ReactFlowProvider><ER snap={snap.data} highlight={highlight} onColumn={onColumn} /></ReactFlowProvider>
            : <Dictionary snap={snap.data} highlight={highlight} onColumn={onColumn} />}
        </>
      )}
    </div>
  );
}

function Coverage({ snap }: { snap: any }) {
  return (
    <details className="coverage small">
      <summary><span className={`pill origin-${snap.origin}`}>{snap.origin}</span> taken {ago(snap.taken_at)} · {snap.migration_ref || "migration unknown"} · sha256 <code>{snap.content_sha256.slice(0, 12)}</code> · inspection coverage</summary>
      <table className="kv">{Object.entries(snap.coverage).map(([k, v]) => <tr key={k}><td>{k.replace(/_/g, " ")}</td><td>{String(v)}</td></tr>)}</table>
    </details>
  );
}

function ER({ snap, highlight, onColumn }: { snap: any; highlight: string | null; onColumn: (c: any) => void }) {
  const { nodes, edges } = useMemo(() => {
    const nodes: Node<TableData>[] = [];
    const edges: Edge[] = [];
    let i = 0;
    snap.content.schemas.forEach((s: any) => {
      s.tables.forEach((t: any) => {
        const col = i % 4, row = Math.floor(i / 4);
        nodes.push({ id: `${s.name}.${t.name}`, type: "table", position: { x: col * 340, y: row * 380 }, data: { t, schema: s.name, mapped: snap.design_objects, highlight, onColumn } });
        i++;
        t.foreign_keys.forEach((f: any) => edges.push({ id: `${s.name}.${t.name}.${f.name}`, source: `${s.name}.${t.name}`, target: `${f.ref_schema}.${f.ref_table}`,
          label: f.columns.join(", "), markerEnd: { type: MarkerType.ArrowClosed }, className: "edge" }));
      });
    });
    return { nodes, edges };
  }, [snap, highlight, onColumn]);
  if (!nodes.length) return <Empty title="This snapshot has no tables." />;
  return (
    <div className="er-canvas">
      <ReactFlow nodes={nodes} edges={edges.filter((e) => nodes.some((n) => n.id === e.target))} nodeTypes={nodeTypes} fitView fitViewOptions={{ padding: 0.1, maxZoom: 1 }} minZoom={0.1} nodesConnectable={false} proOptions={{ hideAttribution: true }}>
        <Background gap={24} size={1} color="#e3e4e8" /><Controls showInteractive={false} />
      </ReactFlow>
    </div>
  );
}

function Dictionary({ snap, highlight, onColumn }: { snap: any; highlight: string | null; onColumn: (c: any) => void }) {
  const [q, setQ] = useState("");
  const rows = snap.content.schemas.flatMap((s: any) => s.tables.flatMap((t: any) => t.columns.map((c: any) => ({ s, t, c }))))
    .filter((r: any) => !q || `${r.s.name}.${r.t.name}.${r.c.name} ${r.c.type}`.toLowerCase().includes(q.toLowerCase()));
  return (
    <div className="table-wrap">
      <div className="pad-sm"><input placeholder="Filter tables, columns or types…" value={q} onChange={(e) => setQ(e.target.value)} /></div>
      <table className="grid dict">
        <thead><tr><th>Schema.table</th><th>Column</th><th>Type</th><th>Null</th><th>Keys</th><th>Default</th><th>Design object</th></tr></thead>
        <tbody>
          {rows.map(({ s, t, c }: any) => {
            const m = snap.design_objects[c.logical_id];
            const fk = t.foreign_keys.find((f: any) => f.columns.includes(c.name));
            const uq = t.unique.some((u: any) => u.columns.includes(c.name));
            return (
              <tr key={c.logical_id} className={highlight === c.logical_id ? "selected" : ""} onClick={() => onColumn(c)}>
                <td className="small">{s.name}.{t.name}</td><td><b>{c.name}</b></td><td><code>{c.type}</code></td><td>{c.nullable ? "yes" : "no"}</td>
                <td className="small">{t.primary_key.includes(c.name) && "PK "}{fk && `FK→${fk.ref_table} `}{uq && "UQ"}</td>
                <td className="small muted">{c.default ?? ""}</td>
                <td>{m ? <Id>{m.stable_id}</Id> : <span className="muted small">not mapped</span>}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

function Compare({ src }: { src: any }) {
  const P = useProject();
  const { toast } = useApp();
  const snaps = src?.snapshots || [];
  const [a, setA] = useState<string>(snaps[0]?.id || "");
  const [b, setB] = useState<string>(snaps[1]?.id || snaps[0]?.id || "");
  useEffect(() => { setA(snaps[0]?.id || ""); setB(snaps[1]?.id || snaps[0]?.id || ""); }, [src?.id]);
  const cmp = useAsync(() => a && b && a !== b ? api.get<any>(`/api/catalog/compare?a=${a}&b=${b}`) : Promise.resolve(null), [a, b, P.version]);
  const [proposal, setProposal] = useState<string | null>(null);
  if (snaps.length < 2) return <Empty title="Comparison needs two snapshots of this source.">Inspect again later, import a file, or build an intended snapshot.</Empty>;
  return (
    <div className="compare">
      <div className="row gap pad-sm">
        <label className="small">From <select value={a} onChange={(e) => setA(e.target.value)}>{snaps.map((x: any) => <option key={x.id} value={x.id}>{x.label} ({x.origin})</option>)}</select></label>
        <label className="small">To <select value={b} onChange={(e) => setB(e.target.value)}>{snaps.map((x: any) => <option key={x.id} value={x.id}>{x.label} ({x.origin})</option>)}</select></label>
        <button className="btn btn-sm" disabled={!cmp.data} onClick={async () => {
          try { setProposal((await api.get<any>(`/api/catalog/proposal?a=${a}&b=${b}`)).markdown); } catch (e: any) { toast(e.message, "error"); }
        }}>Change proposal for owning repo</button>
      </div>
      {a === b && <p className="muted pad-sm">Pick two different snapshots.</p>}
      {cmp.loading && <Loading label="Comparing" />}
      {cmp.error && <ErrorBox error={cmp.error} />}
      {cmp.data && (
        <>
          <div className="pad-sm small">{Object.entries(cmp.data.summary).filter(([, v]) => v).map(([k, v]) => <span key={k} className="pill">{String(v)} {k.replace(/_/g, " ")}</span>)}
            {!cmp.data.changes.length && <span className="muted">No differences.</span>}</div>
          <div className="changes">
            {cmp.data.changes.map((c: any) => (
              <div key={c.change + c.logical_id} className={`change ch-${c.change}`}>
                <div className="row gap wrap">
                  <span className={`pill ch-pill-${c.change}`}>{c.change.replace(/_/g, " ")}</span>
                  <code>{c.logical_id.split("/")[1]}</code>
                  {c.old_type && c.new_type && <span className="small"><code>{c.old_type}</code> → <code>{c.new_type}</code></span>}
                  <span className={`pill cls-${c.classification}`}>{c.classification.replace(/_/g, " ")}</span>
                  {c.review_needed && <span className="pill pill-warn">possible rename: review</span>}
                </div>
                <div className="small muted">{c.explanation}</div>
                {c.possible_rename_to && <div className="small">Could be renamed to <code>{c.possible_rename_to.split(".").pop()}</code> (same type, same table). Explorer does not assume it.</div>}
                {c.design_object && <div className="small">Design object: <button className="linkish" onClick={() => P.select(c.design_object.id)}><Id>{c.design_object.stable_id}</Id> {c.design_object.title}</button></div>}
                {c.affected_requirements.length > 0 && (
                  <div className="affected"><span className="small">Affected requirements:</span>
                    {c.affected_requirements.map((r: any) => (
                      <button key={r.object_id} className={`chip ${r.confirmed ? "" : "possible"}`} onClick={() => P.select(r.object_id)} title={r.path.map((s: any) => s.verb).join(" › ")}>
                        {r.stable_id} {r.direct ? "· direct" : "· indirect"}{r.confirmed ? "" : " · possible"}
                      </button>
                    ))}
                    <button className="btn btn-sm btn-ghost" onClick={() => P.setView("trace", { impact: c.design_object.id })}>Trace impact →</button>
                  </div>
                )}
                {c.unknowns.map((u: string, i: number) => <div key={i} className="unknown small">Unknown: {u}</div>)}
              </div>
            ))}
          </div>
        </>
      )}
      {proposal && (
        <div className="sheet">
          <div className="row gap"><b>Change proposal</b><span className="muted small">For review in the owning repository. Explorer never executes it.</span>
            <button className="btn btn-sm" onClick={() => download("schema-change-proposal.md", proposal, "text/markdown")}>Download .md</button>
            <button className="btn btn-sm" onClick={() => setProposal(null)}>Close</button></div>
          <pre className="md">{proposal}</pre>
        </div>
      )}
    </div>
  );
}
