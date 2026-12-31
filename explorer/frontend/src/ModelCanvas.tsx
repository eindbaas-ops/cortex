// Draw on a model: add, connect, rename and delete on the canvas. Everything is a local draft with undo until it is saved as a revision.
// The side panel lists every element and connection, so the same work can be done with the keyboard alone.
import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ReactFlow, ReactFlowProvider, Background, Controls, MarkerType, ConnectionMode, type Connection, type Edge, type Node } from "@xyflow/react";
import { groupBoxes } from "./layout";
import { ErrorBox, isTyping } from "./util";

export type MNode = { id: string; kind: string; label: string; attrs: any; group?: string };
export type MEdge = { id: string; source: string; target: string; kind: string; label: string; attrs: any };
export type St = { nodes: MNode[]; edges: MEdge[]; groups: { id: string; label: string }[]; attrs?: any };
type Pos = Record<string, { x: number; y: number }>;
type Sel = { type: "node" | "edge"; id: string } | null;

const FLOW_KINDS: [string, string][] = [["process", "Step"], ["decision", "Decision"], ["terminal", "Start or end"], ["io", "Input or output"], ["data", "Data store"], ["event", "Event"], ["preparation", "Rule or preparation"]];
const CARD: [string, string][] = [["one", "exactly one"], ["zero_or_one", "zero or one"], ["one_or_more", "one or more"], ["zero_or_more", "zero or more"]];
const clone = <T,>(x: T): T => JSON.parse(JSON.stringify(x));
const NAME = /^[A-Za-z_]\w*$/;

const fkLabel = (e: MEdge) => `${(e.attrs.from_columns || []).join(", ")} → ${(e.attrs.to_columns || []).join(", ")}`;

export function ModelCanvas({ initial, format, positions, dir, nodeTypes, onSave, onClose }: {
  initial: St; format: string; positions: Pos; dir: "TB" | "LR"; nodeTypes: any;
  onSave: (st: St, pos: Pos, reason: string) => Promise<void>; onClose: () => void;
}) {
  const [doc, setDoc] = useState<{ st: St; pos: Pos }>(() => ({ st: clone(initial), pos: { ...positions } }));
  const past = useRef<{ st: St; pos: Pos }[]>([]);
  const future = useRef<{ st: St; pos: Pos }[]>([]);
  const start = useRef<string | null>(null); // an arrow points away from where the drag began, whichever dot that was
  const [sel, setSel] = useState<Sel>(null);
  const [reason, setReason] = useState("");
  const [err, setErr] = useState<any>(null);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const { st, pos } = doc;
  const isTable = format === "sql_ddl" || format === "mermaid_er";
  const isGraph = format === "json_graph";
  const dirty = past.current.length > 0;

  const change = useCallback((fn: (d: { st: St; pos: Pos }) => void) => {
    setDoc((cur) => { past.current = [...past.current.slice(-99), cur]; future.current = []; const next = clone(cur); fn(next); return next; });
    setErr(null); setNote("");
  }, []);
  const step = useCallback((from: React.MutableRefObject<any[]>, to: React.MutableRefObject<any[]>) => {
    if (!from.current.length) return;
    setDoc((cur) => { const next = from.current[from.current.length - 1]; from.current = from.current.slice(0, -1); to.current = [...to.current, cur]; return next; });
    setSel(null);
  }, []);

  const remove = useCallback((s: Sel) => {
    if (!s) return;
    change((d) => {
      if (s.type === "edge") d.st.edges = d.st.edges.filter((e) => e.id !== s.id);
      else { d.st.nodes = d.st.nodes.filter((n) => n.id !== s.id); d.st.edges = d.st.edges.filter((e) => e.source !== s.id && e.target !== s.id); delete d.pos[s.id]; }
    });
    setSel(null);
  }, [change]);

  useEffect(() => {
    const f = (e: KeyboardEvent) => {
      if (isTyping(e)) return;
      if (/^[1-9[\]]$/.test(e.key) && !e.metaKey && !e.ctrlKey) { e.stopImmediatePropagation(); return; }  // view shortcuts would drop the draft
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z") { e.preventDefault(); e.stopImmediatePropagation(); e.shiftKey ? step(future, past) : step(past, future); }
      else if ((e.key === "Delete" || e.key === "Backspace") && sel) { e.preventDefault(); remove(sel); }
      else if (e.key === "Escape") { e.stopImmediatePropagation(); setSel(null); }
    };
    window.addEventListener("keydown", f, true);
    return () => window.removeEventListener("keydown", f, true);
  }, [sel, remove, step]);
  useEffect(() => {
    if (!dirty) return;
    const f = (e: BeforeUnloadEvent) => { e.preventDefault(); };
    window.addEventListener("beforeunload", f);
    return () => window.removeEventListener("beforeunload", f);
  }, [dirty]);

  const add = (kind: string) => {
    const base = isTable ? "new_table" : "n";
    let i = isTable ? 0 : 1, id = isTable ? base : `${base}1`;
    while (st.nodes.some((n) => n.id === id)) id = `${base}${isTable ? "_" : ""}${++i}`;
    const at = sel?.type === "node" && pos[sel.id] ? { x: pos[sel.id].x + (dir === "LR" ? 260 : 40), y: pos[sel.id].y + (dir === "LR" ? 40 : 130) }
      : { x: 0, y: Math.max(0, ...Object.values(pos).map((p) => p.y + 130)) };
    change((d) => {
      d.st.nodes.push({ id, kind: isTable ? "entity" : kind, label: isTable ? id : `New ${(FLOW_KINDS.find(([k]) => k === kind)?.[1] || kind.replace(/_/g, " ")).toLowerCase()}`,
        attrs: isTable ? { columns: [{ name: "id", type: format === "sql_ddl" ? "bigint" : "int", pk: true, nullable: false }] } : {} });
      d.pos[id] = at;
    });
    setSel({ type: "node", id });
  };

  const connect = (source: string, target: string) => {
    if (!source || !target) return;
    if (isTable && st.nodes.find((n) => n.id === source)?.attrs?.external) { setNote("That table is defined elsewhere, so it cannot get a reference here."); return; }
    let i = st.edges.length + 1; let id = `new${i}`;
    while (st.edges.some((e) => e.id === id)) id = `new${++i}`;
    change((d) => {
      let e: MEdge;
      if (format === "sql_ddl") {
        const from = d.st.nodes.find((n) => n.id === source)!, to = d.st.nodes.find((n) => n.id === target)!;
        const key = (to.attrs.columns || []).find((c: any) => c.pk) || { name: "id", type: "bigint" };
        const col = `${target}_id`;
        from.attrs.columns = from.attrs.columns || [];
        const have = from.attrs.columns.find((c: any) => c.name === col);
        if (have) have.fk = true; else from.attrs.columns.push({ name: col, type: key.type, nullable: true, pk: false, fk: true });
        e = { id, source, target, kind: "fk", label: "", attrs: { from_columns: [col], to_columns: [key.name] } };
        e.label = fkLabel(e);
      } else if (format === "mermaid_er") e = { id, source, target, kind: "relationship", label: "has", attrs: { left: "one", right: "zero_or_more", identifying: true } };
      else e = { id, source, target, kind: isGraph ? (d.st.edges[0]?.kind || "relation") : "flow", label: "", attrs: isGraph ? {} : { style: "solid" } };
      d.st.edges.push(e);
    });
    setSel({ type: "edge", id });
  };

  const setNode = (id: string, fn: (n: MNode, d: St) => void) => change((d) => { const n = d.st.nodes.find((x) => x.id === id); if (n) fn(n, d.st); });
  const setEdge = (id: string, fn: (e: MEdge) => void) => change((d) => { const e = d.st.edges.find((x) => x.id === id); if (e) fn(e); });
  // tables are identified by their name, so renaming one follows through to its references
  const rename = (id: string, name: string) => {
    if (!isTable) { setNode(id, (n) => { n.label = name; }); return true; }
    if (name === id) return true;
    if (!NAME.test(name)) { setNote("Use letters, digits and underscores for a table name, starting with a letter."); return false; }
    if (st.nodes.some((n) => n.id === name)) { setNote(`There is already a table called ${name}.`); return false; }
    change((d) => {
      const n = d.st.nodes.find((x) => x.id === id)!; n.id = n.label = name;
      d.st.edges.forEach((e) => { if (e.source === id) e.source = name; if (e.target === id) e.target = name; });
      d.pos[name] = d.pos[id]; delete d.pos[id];
    });
    setSel({ type: "node", id: name });
    return true;
  };
  const renameColumn = (id: string, i: number, name: string) => {
    if (!NAME.test(name)) { setNote("Use letters, digits and underscores for a column name."); return; }
    change((d) => {
      const c = d.st.nodes.find((x) => x.id === id)!.attrs.columns[i]; const old = c.name; c.name = name;
      d.st.edges.filter((e) => e.kind === "fk").forEach((e) => {
        if (e.source === id) e.attrs.from_columns = e.attrs.from_columns.map((x: string) => (x === old ? name : x));
        if (e.target === id) e.attrs.to_columns = e.attrs.to_columns.map((x: string) => (x === old ? name : x));
        if (e.source === id || e.target === id) e.label = fkLabel(e);
      });
    });
  };

  const save = async () => {
    setBusy(true); setErr(null);
    try { await onSave(st, pos, reason); } catch (e: any) { setErr(e); } finally { setBusy(false); }
  };
  const close = () => { if (!dirty || window.confirm("Discard the changes you have not saved?")) onClose(); };

  const nodes: Node[] = useMemo(() => st.nodes.map((n) => ({ id: n.id, type: "m", position: pos[n.id] || { x: 0, y: 0 }, selected: sel?.type === "node" && sel.id === n.id, data: { ...n, dir, editing: true } })), [st, pos, sel, dir]);
  const edges: Edge[] = useMemo(() => st.edges.map((e) => ({ id: e.id, source: e.source, target: e.target, label: e.label || undefined, selected: sel?.type === "edge" && sel.id === e.id,
    markerEnd: { type: MarkerType.ArrowClosed, width: 16, height: 16 }, interactionWidth: 24, style: { strokeWidth: sel?.type === "edge" && sel.id === e.id ? 2.5 : 1.2, ...(e.attrs?.style === "dotted" ? { strokeDasharray: "4 3" } : {}) },
    labelBgPadding: [4, 2], labelStyle: { fontSize: 11 } })), [st, sel]);
  const [ns, setNs] = useState(nodes);
  useEffect(() => setNs(nodes), [nodes]);

  const name = (id: string) => st.nodes.find((n) => n.id === id)?.label || id;
  const node = sel?.type === "node" ? st.nodes.find((n) => n.id === sel.id) : undefined;
  const edge = sel?.type === "edge" ? st.edges.find((e) => e.id === sel.id) : undefined;
  const kinds = isGraph ? [...new Set([...st.nodes.map((n) => n.kind), "concept", "class", "capability"])].map((k) => [k, k.replace(/_/g, " ")] as [string, string]) : FLOW_KINDS;

  return (
    <div className="canvas-edit">
      <div className="toolbar" role="toolbar" aria-label="Drawing">
        {isTable ? <button className="btn btn-sm" onClick={() => add("entity")}>Add table</button>
          : <select value="" onChange={(e) => e.target.value && add(e.target.value)} aria-label="Add an element"><option value="">Add…</option>{kinds.map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select>}
        <button className="btn btn-sm" onClick={() => step(past, future)} disabled={!past.current.length} title="Ctrl or Cmd + Z">Undo</button>
        <button className="btn btn-sm" onClick={() => step(future, past)} disabled={!future.current.length}>Redo</button>
        <button className="btn btn-sm" onClick={() => remove(sel)} disabled={!sel} title="Delete key">Delete</button>
        <span className="muted small canvas-hint">Drag from one dot to another to connect.</span>
        <span className="grow" />
        <input value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Why this change?" aria-label="Reason for this change" />
        <button className="btn btn-sm btn-primary" onClick={save} disabled={!dirty || busy}>{busy ? "Saving…" : "Save revision"}</button>
        <button className="btn btn-sm" onClick={close}>Close</button>
      </div>
      {(err || note) && <div className="pad-sm">{err ? <ErrorBox error={err} /> : <div className="notice" role="status">{note}</div>}</div>}
      <div className="canvas-grid">
        <div className="canvas-area">
          <ReactFlowProvider>
            <ReactFlow nodes={[...groupBoxes(st, pos), ...ns]} edges={edges} nodeTypes={nodeTypes} fitView fitViewOptions={{ maxZoom: 1.2 }} minZoom={0.1} proOptions={{ hideAttribution: true }} deleteKeyCode={null} connectionMode={ConnectionMode.Loose}
              onNodesChange={(ch) => setNs((cur) => cur.map((n) => { const c: any = ch.find((x: any) => x.id === n.id && x.type === "position" && x.position); return c ? { ...n, position: c.position } : n; }))}
              onNodeDragStop={(_, n) => { const o = pos[n.id]; if (!o || Math.abs(o.x - n.position.x) + Math.abs(o.y - n.position.y) > 1) change((d) => { d.pos[n.id] = { ...n.position }; }); }}
              onNodeClick={(_, n) => setSel({ type: "node", id: n.id })} onEdgeClick={(_, e) => setSel({ type: "edge", id: e.id })} onPaneClick={() => setSel(null)}
              onConnectStart={(_, c) => { start.current = c.nodeId; }}
              onConnect={(c: Connection) => (start.current === c.target ? connect(c.target!, c.source!) : connect(c.source!, c.target!))}>
              <Background gap={20} size={1} /><Controls showInteractive={false} />
            </ReactFlow>
          </ReactFlowProvider>
        </div>
        <aside className="canvas-side" aria-label="Selected element">
          {node ? (
            <div className="col gap" key={node.id}>
              <div className="row gap"><b className="grow">{isTable ? "Table" : "Element"}</b><button className="btn btn-sm btn-ghost" onClick={() => setSel(null)}>Show list</button></div>
              <Field label={isTable ? "Name" : "Text"} value={node.label} onCommit={(v) => v.trim() && rename(node.id, v.trim())} />
              {!isTable && <label className="fld">Kind{isGraph
                ? <Text value={node.kind} list="node-kinds" onCommit={(v) => v.trim() && setNode(node.id, (n) => { n.kind = v.trim(); })} />
                : <select value={node.kind} onChange={(e) => setNode(node.id, (n) => { n.kind = e.target.value; })}>{kinds.map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select>}</label>}
              {isGraph && <datalist id="node-kinds">{kinds.map(([k]) => <option key={k} value={k} />)}</datalist>}
              {!isTable && <Group st={st} node={node} onSet={(g, label) => change((d) => { const n = d.st.nodes.find((x) => x.id === node.id)!; if (!g) delete n.group; else { n.group = g; if (!d.st.groups.some((x) => x.id === g)) d.st.groups.push({ id: g, label: label || g }); }
                d.st.groups = d.st.groups.filter((x) => d.st.nodes.some((y) => y.group === x.id)); })} />}
              {isGraph && <Field label="Definition" value={node.attrs.definition || ""} onCommit={(v) => setNode(node.id, (n) => { if (v) n.attrs.definition = v; else delete n.attrs.definition; })} />}
              {isTable && !node.attrs.external && (
                <fieldset className="cols-edit"><legend>Columns</legend>
                  {(node.attrs.columns || []).map((c: any, i: number) => (
                    <div key={`${i}:${c.name}`} className="col-row">
                      <Text value={c.name} label={`Name of column ${i + 1}`} onCommit={(v) => v.trim() && v !== c.name && renameColumn(node.id, i, v.trim())} />
                      <Text value={c.type || ""} label={`Type of ${c.name}`} onCommit={(v) => setNode(node.id, (n) => { n.attrs.columns[i].type = v.trim() || "text"; })} />
                      <label title="Primary key"><input type="checkbox" checked={!!c.pk} onChange={(e) => setNode(node.id, (n) => { const x = n.attrs.columns[i]; x.pk = e.target.checked; if (x.pk) x.nullable = false; })} /> key</label>
                      {format === "sql_ddl" && <label title="May not be empty"><input type="checkbox" checked={!c.nullable} disabled={!!c.pk} onChange={(e) => setNode(node.id, (n) => { n.attrs.columns[i].nullable = !e.target.checked; })} /> required</label>}
                      <button className="icon-btn" aria-label={`Delete column ${c.name}`} onClick={() => {
                        if (st.edges.some((e) => e.kind === "fk" && ((e.source === node.id && e.attrs.from_columns?.includes(c.name)) || (e.target === node.id && e.attrs.to_columns?.includes(c.name))))) { setNote(`${c.name} is used by a reference. Delete the reference first.`); return; }
                        setNode(node.id, (n) => { n.attrs.columns.splice(i, 1); }); }}>×</button>
                      {c.extra && <code className="muted small col-extra">{c.extra}</code>}
                    </div>))}
                  <button className="btn btn-sm" onClick={() => setNode(node.id, (n) => { n.attrs.columns = n.attrs.columns || []; let k = 1; while (n.attrs.columns.some((c: any) => c.name === `column_${k}`)) k++; n.attrs.columns.push({ name: `column_${k}`, type: "text", nullable: true, pk: false }); })}>Add column</button>
                </fieldset>)}
              <Connect st={st} from={node.id} onConnect={(t) => connect(node.id, t)} />
              <ul className="plain small">{st.edges.filter((e) => e.source === node.id || e.target === node.id).map((e) => <li key={e.id}><button className="linkish" onClick={() => setSel({ type: "edge", id: e.id })}>{name(e.source)} → {name(e.target)}{e.label ? ` (${e.label})` : ""}</button></li>)}</ul>
              <button className="btn btn-sm" onClick={() => remove(sel)}>Delete {isTable ? "table" : "element"}</button>
            </div>
          ) : edge ? (
            <div className="col gap" key={edge.id}>
              <div className="row gap"><b className="grow">Connection</b><button className="btn btn-sm btn-ghost" onClick={() => setSel(null)}>Show list</button></div>
              <div className="small">{name(edge.source)} → {name(edge.target)}</div>
              {edge.kind === "fk" ? <div className="small muted">Foreign key {edge.label}{edge.attrs.actions ? `, ${edge.attrs.actions}` : ""}</div>
                : <Field label="Label" value={edge.label} onCommit={(v) => setEdge(edge.id, (e) => { e.label = v.trim(); })} />}
              {edge.kind === "relationship" && (["left", "right"] as const).map((side) => (
                <label className="fld" key={side}>{name(side === "left" ? edge.source : edge.target)}
                  <select value={edge.attrs[side]} onChange={(ev) => setEdge(edge.id, (e) => { e.attrs[side] = ev.target.value; })}>{CARD.map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select></label>))}
              {isGraph && <Field label="Kind" value={edge.kind} onCommit={(v) => v.trim() && setEdge(edge.id, (e) => { e.kind = v.trim(); })} />}
              {edge.kind === "flow" && <label className="fld">Line<select value={edge.attrs.style || "solid"} onChange={(ev) => setEdge(edge.id, (e) => { e.attrs.style = ev.target.value; })}><option value="solid">solid</option><option value="dotted">dotted</option><option value="thick">thick</option></select></label>}
              {edge.kind !== "fk" && <button className="btn btn-sm" onClick={() => setEdge(edge.id, (e) => { [e.source, e.target] = [e.target, e.source]; if (e.attrs.left) [e.attrs.left, e.attrs.right] = [e.attrs.right, e.attrs.left]; })}>Reverse direction</button>}
              <button className="btn btn-sm" onClick={() => remove(sel)}>Delete connection</button>
            </div>
          ) : (
            <div className="col gap">
              <b>Elements</b>
              <ul className="plain">{st.nodes.map((n) => <li key={n.id}><button className="linkish" onClick={() => setSel({ type: "node", id: n.id })}>{n.label}</button> <span className="muted small">{isTable ? "" : n.kind.replace(/_/g, " ")}</span></li>)}</ul>
              <b>Connections</b>
              {st.edges.length ? <ul className="plain">{st.edges.map((e) => <li key={e.id}><button className="linkish" onClick={() => setSel({ type: "edge", id: e.id })}>{name(e.source)} → {name(e.target)}</button> <span className="muted small">{e.label}</span></li>)}</ul> : <span className="muted small">None yet.</span>}
              {format !== "json_graph" && <p className="muted small">Saving rewrites the source from this drawing. Comments in the source are not carried over. Earlier revisions keep them.</p>}
            </div>
          )}
        </aside>
      </div>
    </div>
  );
}

function Text({ value, onCommit, label, list }: { value: string; onCommit: (v: string) => void; label?: string; list?: string }) {
  const [v, setV] = useState(value);
  useEffect(() => setV(value), [value]);
  return <input value={v} aria-label={label} list={list} onChange={(e) => setV(e.target.value)} onBlur={() => v !== value && onCommit(v)} onKeyDown={(e) => { if (e.key === "Enter") (e.target as HTMLInputElement).blur(); if (e.key === "Escape") setV(value); }} />;
}
function Field({ label, value, onCommit }: { label: string; value: string; onCommit: (v: string) => void }) {
  return <label className="fld">{label}<Text value={value} onCommit={onCommit} /></label>;
}
function Group({ st, node, onSet }: { st: St; node: MNode; onSet: (id: string, label?: string) => void }) {
  const [adding, setAdding] = useState(false);
  if (adding) return <Field label="New group" value="" onCommit={(v) => { setAdding(false); const id = v.trim().replace(/\W+/g, "_"); if (id) onSet(id, v.trim()); }} />;
  return <label className="fld">Group<select value={node.group || ""} onChange={(e) => (e.target.value === "+" ? setAdding(true) : onSet(e.target.value))}>
    <option value="">none</option>{st.groups.map((g) => <option key={g.id} value={g.id}>{g.label}</option>)}<option value="+">New group…</option></select></label>;
}
function Connect({ st, from, onConnect }: { st: St; from: string; onConnect: (t: string) => void }) {
  const [t, setT] = useState("");
  return <div className="row gap"><select className="grow" value={t} onChange={(e) => setT(e.target.value)} aria-label="Connect to"><option value="">Connect to…</option>{st.nodes.filter((n) => n.id !== from).map((n) => <option key={n.id} value={n.id}>{n.label}</option>)}</select>
    <button className="btn btn-sm" disabled={!t} onClick={() => { onConnect(t); setT(""); }}>Connect</button></div>;
}
