// Writing: each piece from idea and sources, through Composer, to review and publication. Read-only view of CORTEX.
import React, { useEffect, useState } from "react";
import { api } from "./api";
import { ago, Empty, ErrorBox, Loading, useAsync } from "./util";

const STAGE_HELP: Record<string, string> = {
  Idea: "Captured, not yet a manuscript",
  Drafting: "Draft in Composer",
  "In review": "Sent to Review; waiting for your decision in CORTEX",
  Approved: "Approved in CORTEX; not yet sent to Convergency",
  "Awaiting confirmation": "Sent; Convergency has not confirmed it yet",
  Live: "Convergency confirmed it is published",
  Revised: "Changed after publication",
};

export function WritingPage() {
  const { data, error, reload } = useAsync(() => api.get<any>(`/api/writing`), []);
  const [open, setOpen] = useState<string | null>(null);
  const [q, setQ] = useState("");
  useEffect(() => {
    const c = document.getElementById("crumbs");
    if (c) c.textContent = "Writing";
    return () => { if (c) c.textContent = ""; };
  }, []);
  if (error) return <div className="page"><ErrorBox error={error} onRetry={reload} /></div>;
  if (!data) return <div className="page"><Loading /></div>;
  if (!data.connected) return <div className="page"><Empty title="CORTEX is not connected">{data.note}</Empty></div>;
  const shown = (data.pieces as any[]).filter((p) => !q || p.title.toLowerCase().includes(q.toLowerCase()));
  const stages: string[] = data.stages.filter((s: string) => s !== "Idea");
  return (
    <div className="page writing">
      <div className="row gap wrap">
        <h1 className="grow">Writing</h1>
        <input placeholder="Filter by title" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Filter pieces" />
        <a className="btn btn-sm" href={data.composer} target="_blank" rel="noreferrer">Open Composer ↗</a>
        {data.convergency?.desk && <a className="btn btn-sm" href={data.convergency.desk} target="_blank" rel="noreferrer" title="Approve and publish here">Editorial desk ↗</a>}
        {data.convergency?.public && <a className="btn btn-sm" href={data.convergency.public} target="_blank" rel="noreferrer">Convergency ↗</a>}
        <button className="btn btn-sm btn-ghost" onClick={reload}>Refresh</button>
      </div>
      <p className="muted small">{data.note} Reading <code>{data.database}</code>.</p>
      {shown.length === 0 ? <Empty title="No manuscripts yet">Start one in Composer; it appears here as soon as it is saved.</Empty> : (
        <div className="stage-board">
          {stages.map((s) => {
            const col = shown.filter((p) => p.stage === s);
            return (
              <section key={s} className="stage-col" aria-label={s}>
                <h3 title={STAGE_HELP[s]}>{s} <span className="muted">{col.length}</span></h3>
                {col.map((p) => (
                  <article key={p.id} className={`piece card ${open === p.id ? "open" : ""}`}>
                    <button className="piece-head" onClick={() => setOpen(open === p.id ? null : p.id)} aria-expanded={open === p.id}>
                      <b>{p.title}</b>
                      <span className="muted small">{p.kind === "newsletterEdition" ? "Newsletter · " : ""}{p.words.toLocaleString()} words · {p.sources.length} source{p.sources.length === 1 ? "" : "s"} · {ago(p.updated_at)}</span>
                    </button>
                    {open === p.id && (
                      <div className="small col gap">
                        {p.ideas.length > 0 && <div><b>From</b>{p.ideas.map((x: any) => <div key={x.id}>{x.title} <span className="muted">({x.kind}, {x.relation})</span></div>)}</div>}
                        {p.sources.length > 0 ? <div><b>Sources</b>{p.sources.map((x: any) => <div key={x.id}>{x.title} <span className="muted">({x.relation})</span></div>)}</div>
                          : <div className="muted">No sources linked yet.</div>}
                        {p.publication && <div><b>Publication</b> {p.publication.approved_at ? `approved ${ago(p.publication.approved_at)}` : "not approved"}
                          {p.publication.revision ? ` · revision ${p.publication.revision}` : ""}
                          {p.publication.receipt ? ` · Convergency: ${p.publication.receipt.status}${p.publication.receipt.persisted ? " (stored)" : ""}` : ""}</div>}
                        <div className="row gap wrap">
                          <a className="btn btn-sm btn-primary" href={p.composer_url} target="_blank" rel="noreferrer">Open in Composer ↗</a>
                          {p.public_url && <a className="btn btn-sm" href={p.public_url} target="_blank" rel="noreferrer">Public page ↗</a>}
                        </div>
                      </div>
                    )}
                  </article>
                ))}
              </section>
            );
          })}
        </div>
      )}
    </div>
  );
}
