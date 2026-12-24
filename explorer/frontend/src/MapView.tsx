import React, { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ReactFlow, ReactFlowProvider, Background, Controls, MiniMap, Handle, Position, MarkerType, useReactFlow,
  type Node, type Edge, type NodeProps, type Connection, type Viewport, applyNodeChanges, type NodeChange,
} from "@xyflow/react";
import "@xyflow/react/dist/style.css";
import { api, type Obj } from "./api";
import { useProject } from "./Project";
import { mapToMermaid } from "./mermaid";
import { MermaidDiagram } from "./MermaidDiagram";
import { FAMILY_GLYPH, href, isTyping, Kbd, navigate, useApp, Empty } from "./util";

const COLUMN: Record<string, number> = {
  objective: 0, stakeholder: 0, process: 0, question: 0, feature: 1, decision: 1, story: 2, requirement: 3,
  criterion: 4, test: 5, service: 3, skill: 4, model: 5, db_table: 6, db_column: 7,
};
const ROW_BAND: Record<string, number> = { service: 1, skill: 1, model: 1 };

type NodeData = { o: Obj; family: string; typeLabel: string; dim: boolean; cycle: boolean };

const ObjNode = memo(({ data, selected }: NodeProps<Node<NodeData>>) => {
  const { o, family, typeLabel, dim, cycle } = data;
  const sub = o.attributes.statement || o.attributes.logical_id?.split("/").pop() || o.attributes.responsibility || o.attributes.then || "";
  return (
    <div className={`node fam-${family} ${selected ? "selected" : ""} ${dim ? "dim" : ""} ${cycle ? "in-cycle" : ""} ${o.design_state === "observed" ? "observed" : ""}`}>
      <Handle type="target" position={Position.Left} />
      <div className="node-head">
        <span className="glyph">{FAMILY_GLYPH[family]}</span>
        <span className="node-type">{typeLabel}</span>
        <code className="sid">{o.stable_id}</code>
        {o.status !== "draft" && <span className={`status status-${o.status}`}>{o.status}</span>}
      </div>
      <div className="node-title">{o.title}</div>
      {sub && <div className="node-sub">{String(sub).slice(0, 90)}</div>}
      {(o.attributes.illustrative || o.attributes.simulated) && <div className="node-flag">{o.attributes.simulated ? "simulated" : "illustrative"}</div>}
      <Handle type="source" position={Position.Right} />
    </div>
  );
});
const nodeTypes = { obj: ObjNode };

export function MapView(props: { savedViews: any[]; onViewsChange: (v: any[]) => void }) {
  return <ReactFlowProvider><MapInner {...props} /></ReactFlowProvider>;
}

function MapInner({ savedViews, onViewsChange }: { savedViews: any[]; onViewsChange: (v: any[]) => void }) {
  const { registry, typeOf, toast } = useApp();
  const P = useProject();
  const rf = useReactFlow();
  const [types, setTypes] = useState<Set<string> | null>(null); // null = all
  const [focus, setFocus] = useState<{ id: string; depth: number; via: string | null } | null>(null);
  const [pending, setPending] = useState<Connection | null>(null);
  const [adding, setAdding] = useState<{ type: string; title: string } | null>(null);
  const [saving, setSaving] = useState<string | null>(null);
  const [nodes, setNodes] = useState<Node<NodeData>[]>([]);
  const [zoom, setZoom] = useState(1);
  const viewportSaved = useRef<any>();
  const initialised = useRef(false);
  // Two visuals of the same map. The choice is remembered in this browser; ?visual=mermaid in a link wins.
  const [visual, setVisual] = useState<"canvas" | "mermaid">(() =>
    (P.params.get("visual") || localStorage.getItem("explorer.mapVisual")) === "mermaid" ? "mermaid" : "canvas");
  const isMermaid = visual === "mermaid";
  const chooseVisual = (v: "canvas" | "mermaid") => {
    setVisual(v);
    localStorage.setItem("explorer.mapVisual", v);
    navigate(href(P.project.id, "map", { ...Object.fromEntries(P.params), visual: v === "mermaid" ? v : null }), true);
  };
  const [direction, setDirection] = useState<"LR" | "TB">("LR");
  const [relation, setRelation] = useState("");
  const [labels, setLabels] = useState<boolean | null>(null); // null = shown while the map is small

  // apply a saved view from the URL (?saved=<id>)
  const savedId = P.params.get("saved");
  useEffect(() => {
    const sv = savedViews.find((v) => v.id === savedId);
    if (!sv) return;
    setTypes(sv.config.types ? new Set(sv.config.types) : null);
    const f = sv.config.focus && P.objects.find((o) => o.stable_id === sv.config.focus);
    setFocus(f ? { id: f.id, depth: sv.config.depth || 2, via: null } : null);
    if (f) P.select(f.id);
    setTimeout(() => rf.fitView({ padding: 0.15, duration: 300 }), 60);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [savedId, savedViews.length]);

  const cycleIds = useMemo(() => new Set(P.cycles.flat()), [P.cycles]);

  const visible = useMemo(() => {
    let objs = P.objects.filter((o) => !types || types.has(o.type_key));
    // A schema read from code brings a hundred columns; they live in the Data model view, not on the map,
    // unless you filter for them or focus on one.
    if (!types && !focus && P.objects.filter((o) => o.type_key === "db_column").length > 30) objs = objs.filter((o) => o.type_key !== "db_column");
    if (focus) {
      const keep = new Set([focus.id]);
      let frontier = [focus.id];
      for (let d = 0; d < focus.depth; d++) {
        const next: string[] = [];
        P.links.forEach((l) => {
          if (focus.via && l.type_key !== focus.via) return;
          for (const [a, b] of [[l.source_id, l.target_id], [l.target_id, l.source_id]]) {
            if (frontier.includes(a) && !keep.has(b)) { keep.add(b); next.push(b); }
          }
        });
        frontier = next;
      }
      objs = P.objects.filter((o) => keep.has(o.id));
    }
    return objs;
  }, [P.objects, P.links, types, focus]);

  const mermaid = useMemo(() => {
    if (!isMermaid) return null;
    const ids = new Set(visible.map((o) => o.id));
    const links = P.links.filter((l) => ids.has(l.source_id) && ids.has(l.target_id) && (!relation || l.type_key === relation));
    const showLabels = labels ?? links.length <= 25;
    return { showLabels, ...mapToMermaid(visible, links, { direction, labels: showLabels, typeOf, linkTypes: registry.link_types }) };
  }, [isMermaid, visible, P.links, relation, labels, direction, typeOf, registry]);
  const mermaidSel = useMemo(() => {
    if (!mermaid || !P.sel) return null;
    const m = P.sel.kind === "object" ? mermaid.objectOf : mermaid.linkOf;
    return Object.keys(m).find((k) => m[k] === P.sel!.id) || null;
  }, [mermaid, P.sel]);

  // node list with positions; unplaced nodes get an automatic slot without moving placed ones
  useEffect(() => {
    const placed = new Set<string>();
    const colCount: Record<number, number> = {};
    const out: Node<NodeData>[] = visible.map((o) => {
      const t = typeOf(o.type_key);
      let x = o.x, y = o.y;
      if (x == null || y == null) {
        const col = COLUMN[o.type_key] ?? 3;
        const n = (colCount[col] = (colCount[col] || 0) + 1);
        x = col * 280; y = (ROW_BAND[o.type_key] ? 900 : 0) + n * 130 + 600;
      } else placed.add(o.id);
      return {
        id: o.id, type: "obj", position: { x, y }, selected: P.sel?.kind === "object" && P.sel.id === o.id,
        data: { o, family: t?.family || "engineering", typeLabel: t?.label || o.type_key, dim: false, cycle: cycleIds.has(o.stable_id) },
      };
    });
    setNodes(out);
  }, [visible, P.sel, typeOf, cycleIds]);

  const edges: Edge[] = useMemo(() => {
    const ids = new Set(visible.map((o) => o.id));
    return P.links.filter((l) => ids.has(l.source_id) && ids.has(l.target_id)).map((l) => ({
      id: l.id, source: l.source_id, target: l.target_id,
      label: zoom >= 0.65 || (P.sel?.kind === "link" && P.sel.id === l.id) || (P.sel?.kind === "object" && (P.sel.id === l.source_id || P.sel.id === l.target_id)) ? l.label : undefined,
      selected: P.sel?.kind === "link" && P.sel.id === l.id,
      className: `edge edge-${l.type_key} ${l.confidence === "inferred" ? "inferred" : ""}`,
      markerEnd: { type: MarkerType.ArrowClosed, width: 16, height: 16 },
      labelBgPadding: [4, 2] as [number, number], labelBgBorderRadius: 4,
      style: l.confidence === "inferred" ? { strokeDasharray: "5 4" } : undefined,
    }));
  }, [P.links, visible, P.sel, zoom >= 0.65]);

  // restore viewport once
  useEffect(() => {
    if (isMermaid) { initialised.current = false; return; } // the canvas restores its viewport when it comes back
    if (initialised.current || !nodes.length) return;
    initialised.current = true;
    api.get<any>(`/api/projects/${P.project.id}/state`).then((st) => {
      if (P.sel?.kind === "object") {
        const n = nodes.find((x) => x.id === P.sel!.id);
        if (n) { rf.setCenter(n.position.x + 110, n.position.y + 40, { zoom: st.viewport?.zoom || 0.9, duration: 0 }); return; }
      }
      if (st.viewport && st.viewport.zoom) { rf.setViewport(st.viewport); setZoom(st.viewport.zoom); return; }
      // first visit: open focused on the first feature rather than shrinking everything to fit
      const f = nodes.find((x) => x.data.o.type_key === "feature");
      if (f && nodes.length > 15) { rf.setCenter(f.position.x + 400, f.position.y + 120, { zoom: 0.8 }); setZoom(0.8); }
      else rf.fitView({ padding: 0.12, maxZoom: 1 });
    }).catch(() => rf.fitView({ padding: 0.12, maxZoom: 1 }));
  }, [nodes, rf, P.project.id, P.sel, isMermaid]);

  // follow selection made elsewhere (inspector, palette, grid): bring it into view
  const lastCentered = useRef<string | null>(null);
  useEffect(() => {
    if (!initialised.current || P.sel?.kind !== "object" || lastCentered.current === P.sel.id) return;
    lastCentered.current = P.sel.id;
    const n = nodes.find((x) => x.id === P.sel!.id);
    if (!n) return;
    const vp = rf.getViewport();
    const el = document.querySelector(".react-flow") as HTMLElement;
    if (!el) return;
    const sx = n.position.x * vp.zoom + vp.x, sy = n.position.y * vp.zoom + vp.y;
    if (sx < 0 || sy < 0 || sx > el.clientWidth - 100 || sy > el.clientHeight - 60) rf.setCenter(n.position.x + 110, n.position.y + 40, { zoom: vp.zoom, duration: 250 });
  }, [P.sel, nodes, rf]);

  const onMoveEnd = useCallback((_: any, vp: Viewport) => {
    setZoom(vp.zoom);
    clearTimeout(viewportSaved.current);
    viewportSaved.current = setTimeout(() => api.put(`/api/projects/${P.project.id}/state`, { viewport: vp }).catch(() => {}), 500);
  }, [P.project.id]);

  const onNodesChange = useCallback((ch: NodeChange<Node<NodeData>>[]) => setNodes((ns) => applyNodeChanges(ch, ns)), []);

  const dragStart = useRef<Record<string, { x: number; y: number }>>({});
  const onNodeDragStart = useCallback((_: any, __: Node, ns: Node[]) => {
    ns.forEach((n) => (dragStart.current[n.id] = { ...n.position }));
  }, []);
  const onNodeDragStop = useCallback(async (_: any, __: Node, ns: Node[]) => {
    const before = ns.map((n) => ({ object_id: n.id, ...(dragStart.current[n.id] || n.position), pinned: true }));
    const after = ns.map((n) => ({ object_id: n.id, x: Math.round(n.position.x), y: Math.round(n.position.y), pinned: true }));
    try {
      await api.put(`/api/projects/${P.project.id}/positions`, { view_key: "map", positions: after });
      P.pushUndo({ label: `move ${ns.length > 1 ? ns.length + " objects" : (ns[0].data as NodeData).o.stable_id}`,
        undo: async () => { await api.put(`/api/projects/${P.project.id}/positions`, { view_key: "map", positions: before }); } });
      await P.reload();
    } catch (e: any) { toast(e.message, "error"); }
  }, [P, toast]);

  const permitted = useCallback((s?: Obj, t?: Obj) => !s || !t ? [] :
    registry.link_types.filter((lt) => lt.source_types.includes(s.type_key) && lt.target_types.includes(t.type_key) && (lt.key !== "supersedes" || s.type_key === t.type_key)),
  [registry]);

  const autoLayout = async () => {
    const pinnedIds = new Set(P.objects.filter((o) => o.pinned).map((o) => o.id));
    const unpinned = P.objects.filter((o) => !pinnedIds.has(o.id));
    if (!unpinned.length) { toast("Every object has an intentional position; nothing to lay out."); return; }
    const maxY = Math.max(0, ...P.objects.filter((o) => pinnedIds.has(o.id)).map((o) => o.y || 0));
    const colCount: Record<number, number> = {};
    const positions = unpinned.map((o) => {
      const col = COLUMN[o.type_key] ?? 3;
      const n = (colCount[col] = (colCount[col] || 0) + 1);
      return { object_id: o.id, x: col * 280, y: maxY + 200 + n * 130, pinned: false };
    });
    await api.put(`/api/projects/${P.project.id}/positions`, { view_key: "map", positions });
    toast(`Placed ${positions.length} object(s); ${pinnedIds.size} intentional position(s) kept.`);
    await P.reload();
  };

  const addObject = async () => {
    if (!adding?.title.trim()) return;
    const el = document.querySelector(".react-flow") as HTMLElement | null;
    const c = el ? rf.screenToFlowPosition({ x: el.getBoundingClientRect().left + el.clientWidth / 2, y: el.getBoundingClientRect().top + el.clientHeight / 2 })
      : { x: 110 + (P.objects.length % 4) * 260, y: 40 };
    const o = await P.createObject(adding.type, adding.title.trim(), { position: { x: Math.round(c.x - 110), y: Math.round(c.y - 40) } });
    setAdding(null);
    if (o) P.select(o.id);
  };

  const saveView = async () => {
    if (!saving?.trim()) return;
    const focusObj = focus && P.byId.get(focus.id);
    try {
      await api.post(`/api/projects/${P.project.id}/views`, { name: saving, view_key: "map",
        config: { types: types ? [...types] : null, focus: focusObj?.stable_id || null, depth: focus?.depth || null } });
      const r = await api.get<any>(`/api/projects/${P.project.id}/views`);
      onViewsChange(r.views); setSaving(null); toast("View saved");
    } catch (e: any) { toast(e.message, "error"); }
  };

  useEffect(() => {
    const f = (e: KeyboardEvent) => {
      if (isTyping(e) || e.metaKey || e.ctrlKey || e.altKey) return;
      if (e.key === "f" && !isMermaid) rf.fitView({ padding: 0.12, duration: 300 });
      if (e.key === "n") { e.preventDefault(); setAdding({ type: "requirement", title: "" }); }
      if (e.key === "." && P.sel?.kind === "object") setFocus(focus ? null : { id: P.sel.id, depth: 1, via: null });
    };
    window.addEventListener("keydown", f);
    return () => window.removeEventListener("keydown", f);
  }, [rf, P.sel, focus, isMermaid]);

  const selObj = P.sel?.kind === "object" ? P.byId.get(P.sel.id) : undefined;
  const linkTypesHere = useMemo(() => [...new Set(P.links.map((l) => l.type_key))], [P.links]);
  const families = [...new Set(registry.object_types.map((t) => t.family))];

  return (
    <div className="mapview">
      <div className="toolbar" role="toolbar" aria-label="Map tools">
        <div className="tb-group" role="group" aria-label="Visual">
          <button className={`btn btn-sm ${isMermaid ? "" : "on"}`} aria-pressed={!isMermaid} onClick={() => chooseVisual("canvas")}>Canvas</button>
          <button className={`btn btn-sm ${isMermaid ? "on" : ""}`} aria-pressed={isMermaid} onClick={() => chooseVisual("mermaid")} title="The same map drawn by Mermaid, with automatic layout">Mermaid</button>
        </div>
        <div className="tb-group">
          {adding ? (
            <form className="inline-form" onSubmit={(e) => { e.preventDefault(); addObject(); }}>
              <select value={adding.type} onChange={(e) => setAdding({ ...adding, type: e.target.value })} aria-label="Type">
                {registry.object_types.map((t) => <option key={t.key} value={t.key}>{t.label}</option>)}
              </select>
              <input autoFocus placeholder="Title" value={adding.title} onChange={(e) => setAdding({ ...adding, title: e.target.value })}
                onKeyDown={(e) => e.key === "Escape" && setAdding(null)} />
              <button className="btn btn-primary btn-sm" type="submit">Add</button>
              <button className="btn btn-sm" type="button" onClick={() => setAdding(null)}>Cancel</button>
            </form>
          ) : <button className="btn btn-sm" onClick={() => setAdding({ type: "requirement", title: "" })} title="Add object (N)">＋ Add <Kbd>N</Kbd></button>}
        </div>
        <div className="tb-group">
          {!isMermaid && <button className="btn btn-sm" onClick={() => rf.fitView({ padding: 0.12, duration: 300 })} title="Fit (F)">Fit <Kbd>F</Kbd></button>}
          <button className={`btn btn-sm ${focus ? "on" : ""}`} disabled={!selObj && !focus} title="Focus on neighbours (.)"
            onClick={() => setFocus(focus ? null : selObj ? { id: selObj.id, depth: 1, via: null } : null)}>
            {focus ? `Focused on ${P.byId.get(focus.id)?.stable_id}` : "Focus"} <Kbd>.</Kbd>
          </button>
          {focus && (
            <>
              <select value={focus.depth} onChange={(e) => setFocus({ ...focus, depth: +e.target.value })} aria-label="Depth">
                {[1, 2, 3].map((d) => <option key={d} value={d}>{d} step{d > 1 ? "s" : ""}</option>)}
              </select>
              <select value={focus.via || ""} onChange={(e) => setFocus({ ...focus, via: e.target.value || null })} aria-label="Expand by relationship">
                <option value="">any relationship</option>
                {linkTypesHere.map((k) => <option key={k} value={k}>via “{registry.link_types.find((l) => l.key === k)?.label}”</option>)}
              </select>
            </>
          )}
          {!isMermaid && <button className="btn btn-sm" onClick={autoLayout} title="Place objects without an intentional position">Tidy unplaced</button>}
          <button className="btn btn-sm" onClick={P.undo} disabled={!P.undoLabel} title={`Undo (⌘Z)${P.undoLabel ? ": " + P.undoLabel : ""}`}>Undo <Kbd>⌘Z</Kbd></button>
        </div>
        <div className="tb-group fams" aria-label="Filter by family">
          {families.map((f) => {
            const keys = registry.object_types.filter((t) => t.family === f).map((t) => t.key);
            const on = !types || keys.some((k) => types.has(k));
            return (
              <button key={f} className={`chip fam-${f} ${on ? "on" : ""}`} title={`Show or hide ${f} objects`}
                onClick={() => {
                  const cur = new Set(types || registry.object_types.map((t) => t.key));
                  keys.forEach((k) => (on ? cur.delete(k) : cur.add(k)));
                  setTypes(cur.size === registry.object_types.length ? null : cur);
                }}>{FAMILY_GLYPH[f]} {f}</button>
            );
          })}
        </div>
        <div className="tb-group right">
          {saving !== null ? (
            <form className="inline-form" onSubmit={(e) => { e.preventDefault(); saveView(); }}>
              <input autoFocus placeholder="View name" value={saving} onChange={(e) => setSaving(e.target.value)} onKeyDown={(e) => e.key === "Escape" && setSaving(null)} />
              <button className="btn btn-sm btn-primary" type="submit">Save</button>
            </form>
          ) : <button className="btn btn-sm" onClick={() => setSaving("")}>Save view</button>}
        </div>
      </div>
      {P.cycles.length > 0 && (
        <div className="banner warn">Dependency cycle: {P.cycles.map((c) => c.join(" → ")).join(" · ")}</div>
      )}
      {pending && (() => {
        const s = P.byId.get(pending.source!), t = P.byId.get(pending.target!);
        const opts = permitted(s, t);
        return (
          <div className="connect-pop" role="dialog" aria-label="Choose relationship">
            <div className="small"><b>{s?.stable_id}</b> → <b>{t?.stable_id}</b></div>
            {!opts.length && <div className="small muted">No relationship is permitted from {typeOf(s!.type_key)?.label} to {typeOf(t!.type_key)?.label}.</div>}
            {opts.map((lt) => (
              <button key={lt.key} className="btn btn-sm block" title={lt.description}
                onClick={async () => { const l = await P.createLink(lt.key, s!.id, t!.id); setPending(null); if (l) P.selectLink(l.id); }}>
                {s?.stable_id} <b>{lt.label}</b> {t?.stable_id}
              </button>
            ))}
            <button className="btn btn-sm btn-ghost block" onClick={() => setPending(null)}>Cancel</button>
          </div>
        );
      })()}
      {!P.objects.length ? (
        <div className="map-empty"><Empty title="This map is empty.">Add the first object with <Kbd>N</Kbd> or the ＋ Add button. Start with a feature, then a story.</Empty></div>
      ) : mermaid && !visible.length ? (
        <div className="map-empty"><Empty title="Nothing to draw.">Every object is hidden by the filters above.</Empty></div>
      ) : mermaid ? (
        <MermaidDiagram code={mermaid.code} name={`${P.project.key}-map`} selected={mermaidSel}
          onPick={(id) => { if (id && mermaid.linkOf[id]) P.selectLink(mermaid.linkOf[id]); else P.select(id ? mermaid.objectOf[id] || null : null); }}
          tools={<div className="tb-group">
            <select value={direction} onChange={(e) => setDirection(e.target.value as "LR" | "TB")} aria-label="Direction">
              <option value="LR">Left to right</option><option value="TB">Top to bottom</option>
            </select>
            <select value={relation} onChange={(e) => setRelation(e.target.value)} aria-label="Relationship">
              <option value="">All relationships</option>
              {linkTypesHere.map((k) => <option key={k} value={k}>Only “{registry.link_types.find((l) => l.key === k)?.label || k}”</option>)}
            </select>
            <label className="row gap small"><input type="checkbox" checked={mermaid.showLabels} onChange={(e) => setLabels(e.target.checked)} /> Relationship names</label>
            <span className="muted small">{visible.length} objects · {mermaid.edgeCount} links · dashed = inferred</span>
          </div>} />
      ) : (
        <ReactFlow
          nodes={nodes} edges={edges} nodeTypes={nodeTypes} onNodesChange={onNodesChange}
          onNodeClick={(_, n) => P.select(n.id)} onEdgeClick={(_, e) => P.selectLink(e.id)} onPaneClick={() => P.select(null)}
          onNodeDragStart={onNodeDragStart} onNodeDragStop={onNodeDragStop} onMoveEnd={onMoveEnd}
          onConnect={(c) => setPending(c)} minZoom={0.1} maxZoom={2} deleteKeyCode={null} selectionKeyCode="Shift"
          multiSelectionKeyCode="Shift" panOnScroll={false} zoomOnPinch panOnDrag proOptions={{ hideAttribution: true }}>
          <Background gap={24} size={1} color="#e3e4e8" />
          <Controls showInteractive={false} position="bottom-left" />
          <MiniMap pannable zoomable position="bottom-right" nodeColor={(n) => {
            const f = (n.data as NodeData).family;
            return ({ business: "#d9a441", engineering: "#6f86e8", data: "#3fb1a5", research: "#a283d6", automation: "#8a929c" } as any)[f] || "#999";
          }} />
        </ReactFlow>
      )}
    </div>
  );
}
