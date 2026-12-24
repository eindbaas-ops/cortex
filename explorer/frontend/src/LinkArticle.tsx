// The CORTEX news hub opens this page in its sidebar to link an article (title and address only) to a concept.
// Nothing is written until the person confirms. The hub is told through postMessage, only if it is the local CORTEX.
import React, { useEffect, useMemo, useState } from "react";
import { api } from "./api";
import { ErrorBox, Loading, useApp, useAsync } from "./util";

const HUB_ORIGINS = ["http://127.0.0.1:4310", "http://localhost:4310"];

function tell(from: string, msg: any) {
  if (window.parent !== window && HUB_ORIGINS.includes(from)) window.parent.postMessage(msg, from);
}

export function LinkArticle({ params }: { params: URLSearchParams }) {
  const { toast } = useApp();
  const title = (params.get("title") || "").slice(0, 300);
  const url = params.get("url") || "";
  const from = params.get("from") || "";
  const n = params.get("n") || "";
  const urlOk = /^https?:\/\/[^\s]+$/i.test(url);
  const home = useAsync(() => api.get<{ workspaces: any[] }>("/api/home"), []);
  const projects = useMemo(() => (home.data?.workspaces || []).filter((w) => !w.is_example && w.role !== "viewer")
    .flatMap((w) => w.projects.map((p: any) => ({ ...p, ws: w.name }))), [home.data]);
  const [pid, setPid] = useState(localStorage.getItem("explorer.linkProject") || "");
  const project = projects.find((p) => p.id === pid) || projects[0];
  const graph = useAsync(() => project ? api.get<any>(`/api/projects/${project.id}/graph`) : Promise.resolve(null), [project?.id]);
  const [q, setQ] = useState("");
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<any>(null);

  useEffect(() => { tell(from, { type: "explorer:link-ready", n }); }, [from, n]);
  useEffect(() => { setDone(null); }, [url]);

  const concepts: any[] = (graph.data?.objects || []).filter((o: any) => o.type_key === "concept");
  const shown = concepts.filter((c) => !q || (c.title + " " + (c.attributes.definition || "")).toLowerCase().includes(q.toLowerCase())).slice(0, 30);
  const exact = concepts.some((c) => c.title.toLowerCase() === q.trim().toLowerCase());

  const save = async (body: any) => {
    if (!project) return;
    setBusy(true);
    try {
      const r = await api.post<any>(`/api/projects/${project.id}/link-article`, { title, url, ...body });
      localStorage.setItem("explorer.linkProject", project.id);
      setDone(r); setQ(""); graph.reload();
      tell(from, { type: "explorer:linked", n, concept: r.concept_title, project: r.project });
    } catch (e: any) { toast(e.message, "error"); }
    setBusy(false);
  };

  if (!urlOk) return <div className="page link-article"><h2>Link an article</h2><p>This link can't be used: only http and https addresses.</p></div>;
  if (home.error) return <div className="page"><ErrorBox error={home.error} onRetry={home.reload} /></div>;
  if (!home.data) return <div className="page"><Loading /></div>;
  return (
    <div className="page link-article col gap">
      <h2>Link an article to a concept</h2>
      <div className="card pad small"><b>{title || url}</b><div className="muted ellipsis"><a href={url} target="_blank" rel="noreferrer">{url}</a></div>
        <div className="muted">Only the title and the link are kept, as an unverified source.</div></div>
      {!projects.length ? <p className="muted">Create a project first; the concept lives in a project.</p> : (
        <>
          <label className="small col">Project
            <select value={project?.id || ""} onChange={(e) => { setPid(e.target.value); setQ(""); }}>
              {projects.map((p) => <option key={p.id} value={p.id}>{p.key} · {p.name}</option>)}
            </select></label>
          <input autoFocus placeholder="Search concepts, or type a new one" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Concept" />
          {graph.data ? (
            <div className="col concept-list">
              {shown.map((c) => (
                <button key={c.id} className="q-item" disabled={busy} onClick={() => save({ concept_id: c.id })}>
                  <b>{c.title}</b> <span className="muted small">{c.stable_id}</span>
                  {c.attributes.definition && <div className="muted small">{c.attributes.definition}</div>}
                </button>
              ))}
              {!shown.length && !q && <p className="muted small">No concepts in this project yet. Type one to create it.</p>}
              {q.trim() && !exact && <button className="btn" disabled={busy} onClick={() => save({ new_concept: q.trim() })}>Create concept “{q.trim()}” and link</button>}
            </div>
          ) : <Loading />}
        </>
      )}
      {done && <div className="banner ok small">Linked to <b>{done.concept_title}</b> in {done.project}{done.already_linked ? " (it already was)" : ""}.
        {" "}{done.source_reused ? `Reused source ${done.source}.` : `New source ${done.source}.`}</div>}
    </div>
  );
}
