import React, { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { api, ApiError, type Graph, type Link, type Obj } from "./api";
import { Inspector } from "./Inspector";
import { MapView } from "./MapView";
import { RequirementsView } from "./RequirementsView";
import { DataModelView } from "./DataModelView";
import { TraceView } from "./TraceView";
import { ReviewView } from "./ReviewView";
import { GovernanceView, RetrievalView, SourcesView, VocabularyView } from "./LabViews";
import { GuidedPanel, PracticeView, useGuided } from "./Practice";
import { ModelsView } from "./Library";
import { ErrorBox, href, isTyping, Kbd, Loading, navigate, type Route, useApp, ago } from "./util";

export type ViewDef = { key: string; label: string; short: string };
const ALL_VIEWS: Record<string, ViewDef> = {
  map: { key: "map", label: "Project map", short: "Map" },
  vocabulary: { key: "vocabulary", label: "Vocabulary", short: "Vocabulary" },
  sources: { key: "sources", label: "Sources", short: "Sources" },
  governance: { key: "governance", label: "Governance", short: "Governance" },
  retrieval: { key: "retrieval", label: "Retrieval", short: "Retrieval" },
  practice: { key: "practice", label: "Practice", short: "Practice" },
  requirements: { key: "requirements", label: "Requirements", short: "Reqs" },
  data: { key: "data", label: "Data model", short: "Data" },
  trace: { key: "trace", label: "Traceability", short: "Trace" },
  models: { key: "models", label: "Models", short: "Models" },
  review: { key: "review", label: "Review", short: "Review" },
};
// Only views that have something to work on: the lab views where the context lab lives, requirement views where there
// are requirements, the data model where there are tables.
export function viewsFor(p: Graph["project"], objects: Obj[]): ViewDef[] {
  const has = (t: string) => objects.some((o) => o.type_key === t);
  const keys = ["map"];
  if (p.workspace_slug === "example-delta") keys.push("vocabulary", "sources", "governance", "retrieval", "practice");
  else {
    // real projects: Sources is where a repository or folder is connected; search and vocabulary follow once there are sources
    if (has("source") || has("concept")) keys.push("vocabulary");
    keys.push("sources");
    if (has("source")) keys.push("retrieval");
  }
  if (has("requirement")) keys.push("requirements");
  if (has("db_table")) keys.push("data");
  if (has("requirement")) keys.push("trace");
  keys.push("models", "review");
  return keys.map((k) => ALL_VIEWS[k]);
}
export const VIEWS = Object.values(ALL_VIEWS);

type UndoEntry = { label: string; undo: () => Promise<void> };
type Sel = { kind: "object" | "link"; id: string } | null;

type PCtx = {
  project: Graph["project"]; objects: Obj[]; links: Link[]; cycles: string[][];
  byId: Map<string, Obj>; reload: () => Promise<void>; version: number;
  sel: Sel; select: (id: string | null) => void; selectLink: (id: string | null) => void;
  view: string; setView: (v: string, extra?: Record<string, string>) => void; params: URLSearchParams;
  pushUndo: (e: UndoEntry) => void; undo: () => void; undoLabel: string | null;
  createObject: (type_key: string, title: string, opts?: { attributes?: any; position?: { x: number; y: number }; link?: any; status?: string }) => Promise<Obj | null>;
  patchObject: (o: { id: string; lock_version: number; stable_id: string }, changes: any, reason?: string) => Promise<any>;
  createLink: (type_key: string, source_id: string, target_id: string, extra?: any) => Promise<Link | null>;
  deleteLink: (l: { id: string; type_key: string; source_id?: string; target_id?: string }) => Promise<void>;
  lastVisit: string | null; inspectorOpen: boolean; setInspectorOpen: (b: boolean) => void;
};
export const ProjectCtx = createContext<PCtx>(null as any);
export const useProject = () => useContext(ProjectCtx);

export function ProjectPage({ route }: { route: Extract<Route, { page: "project" }> }) {
  const { toast } = useApp();
  const [graph, setGraph] = useState<Graph | null>(null);
  const [error, setError] = useState<any>(null);
  const [version, setVersion] = useState(0);
  const [undoStack, setUndo] = useState<UndoEntry[]>([]);
  const [lastVisit, setLastVisit] = useState<string | null>(null);
  const [changesSince, setChangesSince] = useState<number>(0);
  const [navOpen, setNavOpen] = useState(() => window.innerWidth > 1100);
  const [inspectorOpen, setInspectorOpen] = useState(() => window.innerWidth > 1280 || /[?&](sel|link)=/.test(location.hash));
  const [views, setViews] = useState<any[]>([]);
  const pid = route.projectId;
  const view = route.view || "map";
  const selId = route.params.get("sel");
  const linkId = route.params.get("link");
  const sel: Sel = linkId ? { kind: "link", id: linkId } : selId ? { kind: "object", id: selId } : null;

  const reload = useCallback(async () => {
    try {
      const g = await api.get<Graph>(`/api/projects/${pid}/graph`);
      setGraph(g); setVersion((v) => v + 1); setError(null);
    } catch (e) { setError(e); }
  }, [pid]);

  // first open: restore last view/selection, note the previous visit, then mark this visit
  useEffect(() => {
    (async () => {
      try {
        const st = await api.get<any>(`/api/projects/${pid}/state`);
        setLastVisit(st.last_seen_at);
        if (!route.view) navigate(href(pid, st.last_view || "map", { sel: st.selected_id }), true);
        if (st.last_seen_at) {
          const r = await api.get<any>(`/api/projects/${pid}/review?since=${encodeURIComponent(st.last_seen_at)}`);
          setChangesSince(r.changed.length);
        }
        await api.post(`/api/projects/${pid}/seen`);
        api.get<any>(`/api/projects/${pid}/views`).then((r) => setViews(r.views)).catch(() => {});
      } catch (e) { setError(e); }
    })();
    reload();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pid]);

  // persist last view and selection
  const persist = useRef<any>();
  useEffect(() => {
    clearTimeout(persist.current);
    persist.current = setTimeout(() => {
      api.put(`/api/projects/${pid}/state`, { last_view: view, selected_id: sel?.kind === "object" ? sel.id : null }).catch(() => {});
    }, 400);
  }, [pid, view, sel?.id, sel?.kind]);

  const setParams = useCallback((v: string, p: Record<string, string | null | undefined>) => {
    const q = new URLSearchParams(location.hash.split("?")[1] || "");
    Object.entries(p).forEach(([k, val]) => (val ? q.set(k, val) : q.delete(k)));
    const obj: Record<string, string> = {};
    q.forEach((val, k) => (obj[k] = val));
    navigate(href(pid, v, obj), true);
  }, [pid]);

  const select = useCallback((id: string | null) => { setParams(view, { sel: id, link: null }); if (id) setInspectorOpen(true); }, [view, setParams]);
  const selectLink = useCallback((id: string | null) => { setParams(view, { link: id, sel: null }); if (id) setInspectorOpen(true); }, [view, setParams]);
  const setView = useCallback((v: string, extra: Record<string, string> = {}) => {
    const keep: Record<string, string> = {};
    if (selId) keep.sel = selId;
    if (linkId) keep.link = linkId;
    navigate(href(pid, v, { ...keep, ...extra }));
  }, [pid, selId, linkId]);

  // lab and model views carry their own detail panes: start them with the inspector closed unless something is selected
  useEffect(() => {
    if (["vocabulary", "sources", "governance", "retrieval", "practice", "models"].includes(view) && !selId && !linkId) setInspectorOpen(false);
  }, [view]); // eslint-disable-line react-hooks/exhaustive-deps

  const pushUndo = useCallback((e: UndoEntry) => setUndo((s) => [...s.slice(-49), e]), []);
  const undo = useCallback(async () => {
    const e = undoStack[undoStack.length - 1];
    if (!e) { toast("Nothing to undo", "warn"); return; }
    setUndo((s) => s.slice(0, -1));
    try { await e.undo(); toast(`Undid: ${e.label}`); await reload(); }
    catch (err: any) { toast(`Could not undo ${e.label}: ${err.message}`, "error"); }
  }, [undoStack, toast, reload]);

  const byId = useMemo(() => new Map((graph?.objects || []).map((o) => [o.id, o])), [graph]);
  const shown = useMemo(() => (graph ? viewsFor(graph.project, graph.objects) : []), [graph]);
  const viewsRef = useRef<ViewDef[]>([]);
  viewsRef.current = shown;
  const guided = useGuided();

  const createObject: PCtx["createObject"] = async (type_key, title, opts = {}) => {
    try {
      const r = await api.post<any>(`/api/projects/${pid}/objects`, { type_key, title, attributes: opts.attributes || {}, position: opts.position, link: opts.link, status: opts.status || "draft" });
      const o: Obj = r.object;
      pushUndo({ label: `create ${o.stable_id}`, undo: async () => {
        const cur = await api.get<Obj>(`/api/objects/${o.id}`);
        await api.post(`/api/objects/${o.id}/retire`, { expected_version: cur.lock_version, reason: "Undo create" });
      } });
      r.link?.warnings?.forEach((w: any) => toast(w.message, "warn"));
      await reload();
      return o;
    } catch (e: any) { toast(e.message, "error"); return null; }
  };

  const patchObject: PCtx["patchObject"] = async (o, changes, reason = "") => {
    const before = await api.get<any>(`/api/objects/${o.id}`).catch(() => null);
    const r = await api.patch<any>(`/api/objects/${o.id}`, { expected_version: o.lock_version, ...changes, reason });
    if (before) {
      const prev: any = {};
      if ("title" in changes) prev.title = before.title;
      if ("status" in changes) prev.status = before.status;
      if (changes.attributes) {
        prev.attributes = {};
        Object.keys(changes.attributes).forEach((k) => (prev.attributes[k] = before.attributes[k] ?? null));
      }
      pushUndo({ label: `edit ${o.stable_id}`, undo: async () => {
        const cur = await api.get<any>(`/api/objects/${o.id}`);
        await api.patch(`/api/objects/${o.id}`, { expected_version: cur.lock_version, ...prev, reason: "Undo edit" });
      } });
    }
    await reload();
    return r;
  };

  const createLink: PCtx["createLink"] = async (type_key, source_id, target_id, extra = {}) => {
    try {
      const l = await api.post<Link>(`/api/links`, { type_key, source_id, target_id, ...extra });
      l.warnings?.forEach((w) => toast(w.message, "warn"));
      pushUndo({ label: "link", undo: async () => { await api.del(`/api/links/${l.id}?reason=Undo`); } });
      await reload();
      return l;
    } catch (e: any) { toast(e.message, "error"); return null; }
  };

  const deleteLink: PCtx["deleteLink"] = async (l) => {
    try {
      const full = await api.get<any>(`/api/links/${l.id}`);
      await api.del(`/api/links/${l.id}`);
      pushUndo({ label: "remove link", undo: async () => {
        await api.post(`/api/links`, { type_key: full.type_key, source_id: full.source_id, target_id: full.target_id, confidence: full.confidence, rationale: full.rationale, reason: "Undo remove" });
      } });
      await reload();
    } catch (e: any) { toast(e.message, "error"); }
  };

  useEffect(() => {
    const f = (e: KeyboardEvent) => {
      if (isTyping(e)) return;
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z" && !e.shiftKey) { e.preventDefault(); undo(); return; }
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      const n = parseInt(e.key, 10);
      if (n >= 1 && n <= viewsRef.current.length) { setView(viewsRef.current[n - 1].key); }
      if (e.key === "Escape") { select(null); }
      if (e.key === "[") setNavOpen((x) => !x);
      if (e.key === "]") setInspectorOpen((x) => !x);
    };
    window.addEventListener("keydown", f);
    return () => window.removeEventListener("keydown", f);
  }, [undo, setView, select]);

  if (error && !graph) return <div className="page"><ErrorBox error={error} onRetry={reload} />
    <p><a href="#/">Back to home</a></p></div>;
  if (!graph) return <div className="page"><Loading label="Opening project" /></div>;
  const p = graph.project;
  const crumbs = document.getElementById("crumbs");
  const ctx: PCtx = {
    project: p, objects: graph.objects, links: graph.links, cycles: graph.cycles, byId, reload, version,
    sel, select, selectLink, view, setView, params: route.params, pushUndo, undo,
    undoLabel: undoStack.length ? undoStack[undoStack.length - 1].label : null,
    createObject, patchObject, createLink, deleteLink, lastVisit, inspectorOpen, setInspectorOpen,
  };
  const V = shown.find((v) => v.key === view) || ALL_VIEWS[view] || shown[0];
  const isLab = p.workspace_slug === "example-delta";
  return (
    <ProjectCtx.Provider value={ctx}>
      {crumbs && createPortal(
        <nav aria-label="Breadcrumbs">
          <a href="#/">{p.workspace_name}</a><span className="sep">/</span>
          <a href={href(p.id, "map")}>{p.key} · {p.name}</a><span className="sep">/</span><span>{V.label}</span>
          {p.workspace_is_example && <span className="pill pill-example">example</span>}
        </nav>, crumbs)}
      <div className={`project ${navOpen ? "" : "nav-collapsed"} ${inspectorOpen ? "" : "inspector-collapsed"}`}>
        <aside className="leftnav" aria-label="Project navigation">
          <button className="collapse" onClick={() => setNavOpen(!navOpen)} title="Toggle navigation ([)">{navOpen ? "‹" : "›"}</button>
          <div className="nav-section">
            {shown.map((v, i) => (
              <button key={v.key} className={`nav-item ${v.key === view ? "active" : ""}`} onClick={() => setView(v.key)} title={`${v.label} (${i + 1})`}>
                <span className="nav-num">{i + 1}</span><span className="nav-label">{v.label}</span>
              </button>
            ))}
          </div>
          {navOpen && (
            <>
              <div className="nav-section">
                <div className="nav-heading">Purpose</div>
                <p className="small">{p.purpose || <span className="muted">Not written yet.</span>}</p>
                {p.next_decision && <><div className="nav-heading">Next decision</div><p className="small">{p.next_decision}</p></>}
              </div>
              {changesSince > 0 && (
                <button className="since-banner" onClick={() => setView("review")}>
                  {changesSince} change{changesSince === 1 ? "" : "s"} since your last visit ({ago(lastVisit)}) →
                </button>
              )}
              <div className="nav-section">
                <div className="nav-heading">Saved views</div>
                {!views.length && <p className="muted small">None yet. Save one from the map.</p>}
                {views.map((sv) => (
                  <button key={sv.id} className="nav-item small" onClick={() => {
                    const extra: Record<string, string> = { saved: sv.id };
                    navigate(href(p.id, sv.view_key, extra));
                  }}><span className="nav-label">{sv.name}</span></button>
                ))}
              </div>
              <div className="nav-foot muted small">
                <div><Kbd>1</Kbd>–<Kbd>{Math.min(shown.length, 9)}</Kbd> views · <Kbd>⌘K</Kbd> search</div>
                {isLab && (
                  <label className="row gap guided-toggle" title="Show the goal, worked example, task, hint and checks of your current exercise above every view">
                    <input type="checkbox" checked={guided.on} onChange={(e) => guided.set(e.target.checked)} /> Guided mode
                  </label>
                )}
                <div><Kbd>⌘Z</Kbd> undo{ctx.undoLabel ? ` (${ctx.undoLabel})` : ""} · <Kbd>[</Kbd><Kbd>]</Kbd> panels</div>
              </div>
            </>
          )}
        </aside>
        <section className="center" aria-label={V.label}>
          <nav className="view-switcher" aria-label="Views">
            {shown.map((v) => <button key={v.key} className={v.key === view ? "active" : ""} aria-current={v.key === view ? "page" : undefined} onClick={() => setView(v.key)}>{v.short}</button>)}
            {isLab && <button className={guided.on ? "active" : ""} onClick={() => guided.set(!guided.on)} aria-pressed={guided.on}>Guided</button>}
          </nav>
          {isLab && guided.on && view !== "practice" && <GuidedPanel view={view} />}
          {view === "map" && <MapView savedViews={views} onViewsChange={setViews} />}
          {view === "vocabulary" && <VocabularyView />}
          {view === "sources" && <SourcesView />}
          {view === "governance" && <GovernanceView />}
          {view === "retrieval" && <RetrievalView />}
          {view === "practice" && <PracticeView />}
          {view === "models" && <ModelsView />}
          {view === "requirements" && <RequirementsView />}
          {view === "data" && <DataModelView />}
          {view === "trace" && <TraceView />}
          {view === "review" && <ReviewView />}
        </section>
        <aside className="inspector" aria-label="Inspector">
          <button className="collapse" onClick={() => setInspectorOpen(!inspectorOpen)} title="Toggle inspector (])">{inspectorOpen ? "›" : "‹"}</button>
          {inspectorOpen && <Inspector />}
        </aside>
      </div>
    </ProjectCtx.Provider>
  );
}

export function conflictMessage(e: any): string | null {
  return e instanceof ApiError && e.code === "edit_conflict" ? e.message : null;
}
