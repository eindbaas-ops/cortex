import { LinkArticle } from "./LinkArticle";
import { WritingPage } from "./Writing";
import { LawPage } from "./Law";
import { PiecesPage } from "./Pieces";
import React, { useCallback, useEffect, useRef, useState } from "react";
import { api, getActor, setActor, type Registry } from "./api";
import { Home } from "./Home";
import { ProjectPage } from "./Project";
import { LibraryPage } from "./Library";
import { AppCtx, ErrorBox, Id, Kbd, Loading, navigate, href, type Session, TypeTag, useRoute, useToasts, isTyping } from "./util";

export function App() {
  const [session, setSession] = useState<Session | null>(null);
  const [registry, setRegistry] = useState<Registry | null>(null);
  const [error, setError] = useState<any>(null);
  const { toast, view: toasts } = useToasts();
  const route = useRoute();
  const [paletteOpen, setPaletteOpen] = useState(false);

  const load = useCallback(() => {
    setError(null);
    Promise.all([api.get<Session>("/api/session"), api.get<Registry>("/api/registry")])
      .then(([s, r]) => { setSession(s); setRegistry(r); document.title = s.product_name; })
      .catch(setError);
  }, []);
  useEffect(load, [load]);

  useEffect(() => {
    const f = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") { e.preventDefault(); setPaletteOpen(true); }
      else if (e.key === "/" && !isTyping(e)) { e.preventDefault(); setPaletteOpen(true); }
    };
    window.addEventListener("keydown", f);
    return () => window.removeEventListener("keydown", f);
  }, []);

  if (error) return <div className="boot"><ErrorBox error={error} onRetry={load} /></div>;
  if (!session || !registry) return <div className="boot"><Loading label="Opening workspace" /></div>;

  const typeOf = (k: string) => registry.object_types.find((t) => t.key === k);
  return (
    <AppCtx.Provider value={{ registry, session, toast, typeOf, reloadSession: load }}>
      <div className="app">
        <header className="topbar">
          <a className="brand" href="#/" title="Home">{session.product_name}</a>
          <div id="crumbs" className="crumbs" />
          {session.writing && <a className={`btn btn-sm btn-ghost ${route.page === "writing" ? "on" : ""}`} href="#/writing" title="Your pieces from Composer to Convergency">Writing</a>}
          <a className={`btn btn-sm btn-ghost ${route.page === "law" ? "on" : ""}`} href="#/law" title="Dutch and EU law from the official sources">Law</a>
          {session.composer && <a className={`btn btn-sm btn-ghost ${route.page === "pieces" ? "on" : ""}`} href="#/pieces" title="Edit and publish on Convergency">Pieces</a>}
          <a className={`btn btn-sm btn-ghost ${route.page === "library" ? "on" : ""}`} href="#/library" title="Every model across your workspaces">Model library</a>
          <button className="search-trigger" onClick={() => setPaletteOpen(true)} aria-label="Search">
            <span>Search title, ID or column</span><Kbd>⌘K</Kbd>
          </button>
          <details className="integrations">
            <summary title="What the Explorer is connected to">
              <span className={`dot ${session.integrations.some((i) => i.enabled) ? "dot-on" : "dot-off"}`} /> Connected
            </summary>
            <div className="popover">
              <div className="popover-title">Connections on this machine</div>
              {session.integrations.map((i) => (
                <div key={i.key} className="integration-row"><b>{i.label}</b> <span className={`pill ${i.enabled ? "pill-ok" : ""}`}>{i.state}</span><div className="muted small">{i.note}</div></div>
              ))}
            </div>
          </details>
          {session.owner ? (
            session.practising ? (
              <span className="actor"><span className="pill sim-pill" title="A fictional practice persona. It can only see the example workspaces.">practising as {session.actor.display_name}</span>
                <button className="btn btn-sm" onClick={() => { setActor(""); load(); navigate("#/"); }}>Back to my work</button></span>
            ) : <span className="actor muted small" title="This Explorer runs on your machine and only listens to this machine.">{session.actor.display_name} · this Mac</span>
          ) : (
          <label className="actor" title="Local identity selector. There is no real authentication: switching identities is a simulation. The server enforces each identity's workspace membership and grants.">
            <span className="muted small">as</span>
            <select value={getActor() || session.actor.handle} onChange={(e) => { setActor(e.target.value); load(); navigate("#/"); }}>
              <optgroup label="Local users">{session.users.filter((u) => !u.simulated).map((u) => <option key={u.handle} value={u.handle}>{u.display_name}</option>)}</optgroup>
              {session.users.some((u) => u.simulated) && <optgroup label="Simulated personas (no real authentication)">
                {session.users.filter((u) => u.simulated).map((u) => <option key={u.handle} value={u.handle}>{u.display_name}{u.kind === "service" ? " · service" : ""}</option>)}</optgroup>}
            </select>
            <span className="pill sim-pill" title="No real sign-in. Approvals made here are local and simulated.">simulation</span>
          </label>
          )}
        </header>
        <main className="main">
          {route.page === "home" ? <Home key={session.actor.handle} /> : route.page === "library" ? <LibraryPage key={session.actor.handle} /> : route.page === "writing" ? <WritingPage key={session.actor.handle} /> : route.page === "pieces" && session.composer ? <PiecesPage /> : route.page === "pieces" ? <Home key={session.actor.handle} /> : route.page === "law" ? <LawPage params={route.params} /> : route.page === "link-article" ? <LinkArticle key={route.params.toString()} params={route.params} /> : <ProjectPage key={route.projectId + session.actor.handle} route={route} />}
        </main>
        {paletteOpen && <Palette onClose={() => setPaletteOpen(false)} projectId={route.page === "project" ? route.projectId : undefined} />}
        {toasts}
      </div>
    </AppCtx.Provider>
  );
}

function Palette({ onClose, projectId }: { onClose: () => void; projectId?: string }) {
  const [q, setQ] = useState("");
  const [res, setRes] = useState<any[]>([]);
  const [i, setI] = useState(0);
  const [scope, setScope] = useState(projectId ? "project" : "all");
  const ref = useRef<HTMLInputElement>(null);
  useEffect(() => ref.current?.focus(), []);
  useEffect(() => {
    if (!q.trim()) { setRes([]); return; }
    const t = setTimeout(() => {
      const p = scope === "project" && projectId ? `&project=${projectId}` : "";
      api.get<{ results: any[] }>(`/api/search?q=${encodeURIComponent(q)}${p}`).then((r) => { setRes(r.results); setI(0); }).catch(() => setRes([]));
    }, 120);
    return () => clearTimeout(t);
  }, [q, scope, projectId]);
  const open = (r: any) => {
    const view = r.type_key === "db_column" || r.type_key === "db_table" ? "map" : "map";
    navigate(href(r.project_id, view, { sel: r.id }));
    onClose();
  };
  return (
    <div className="palette-backdrop" onMouseDown={onClose}>
      <div className="palette" onMouseDown={(e) => e.stopPropagation()} role="dialog" aria-label="Search">
        <div className="palette-input">
          <input ref={ref} value={q} placeholder="Search by title, stable ID (REQ-001) or schema object (source_revision)"
            onChange={(e) => setQ(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Escape") onClose();
              if (e.key === "ArrowDown") { e.preventDefault(); setI((x) => Math.min(x + 1, res.length - 1)); }
              if (e.key === "ArrowUp") { e.preventDefault(); setI((x) => Math.max(x - 1, 0)); }
              if (e.key === "Enter" && res[i]) open(res[i]);
            }} />
          {projectId && (
            <select value={scope} onChange={(e) => setScope(e.target.value)} aria-label="Scope">
              <option value="project">This project</option><option value="all">All my workspaces</option>
            </select>
          )}
        </div>
        <div className="palette-results">
          {q && !res.length && <div className="muted pad">No matches in workspaces you can access.</div>}
          {res.map((r, n) => (
            <button key={r.id} className={`palette-row ${n === i ? "active" : ""}`} onMouseEnter={() => setI(n)} onClick={() => open(r)}>
              <TypeTag type={r.type_key} compact /> <Id>{r.stable_id}</Id> <span className="grow">{r.title}</span>
              {r.logical_id && <code className="muted small">{r.logical_id.split("/").pop()}</code>}
              <span className="muted small">{r.project_key}</span>
            </button>
          ))}
        </div>
        <div className="palette-foot muted small"><Kbd>↑</Kbd><Kbd>↓</Kbd> move · <Kbd>↵</Kbd> open · <Kbd>esc</Kbd> close</div>
      </div>
    </div>
  );
}
