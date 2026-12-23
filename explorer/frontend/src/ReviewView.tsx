import React, { useEffect, useState } from "react";
import { api } from "./api";
import { useProject } from "./Project";
import { ago, download, Empty, ErrorBox, Id, Loading, TypeTag, useApp, useAsync } from "./util";

export function ReviewView() {
  const P = useProject();
  const [tab, setTab] = useState<"daily" | "approvals">((P.params.get("tab") as any) || "daily");
  return (
    <div className="reviewview">
      <div className="toolbar">
        <div className="tabs inline" role="tablist">
          <button role="tab" aria-selected={tab === "daily"} className={`tab ${tab === "daily" ? "active" : ""}`} onClick={() => setTab("daily")}>Daily review</button>
          <button role="tab" aria-selected={tab === "approvals"} className={`tab ${tab === "approvals" ? "active" : ""}`} onClick={() => setTab("approvals")}>Approvals, exports and evidence</button>
        </div>
      </div>
      <div className="review-scroll">{tab === "daily" ? <Daily /> : <Approvals />}</div>
    </div>
  );
}

function Daily() {
  const P = useProject();
  const { toast } = useApp();
  const [range, setRange] = useState<"visit" | "week" | "all">(P.lastVisit ? "visit" : "week");
  const since = range === "visit" ? P.lastVisit : range === "week" ? new Date(Date.now() - 7 * 864e5).toISOString() : null;
  const r = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/review${since ? `?since=${encodeURIComponent(since)}` : ""}`), [P.project.id, P.version, since]);
  if (r.error) return <ErrorBox error={r.error} onRetry={r.reload} />;
  if (!r.data) return <Loading label="Preparing review" />;
  const d = r.data;
  const Item = ({ id, children }: { id?: string; children: React.ReactNode }) => (
    <button className={`q-item ${id && P.sel?.kind === "object" && P.sel.id === id ? "on" : ""}`} onClick={() => id && P.select(id)}>{children}</button>
  );
  const props: any[] = d.proposals || [];
  const decide = async (x: any, accept: boolean) => {
    try {
      if (accept) await api.patch(`/api/objects/${x.id}`, { expected_version: x.lock_version, status: "open", reason: "Accepted in review" });
      else await api.post(`/api/objects/${x.id}/retire`, { expected_version: x.lock_version, reason: "Rejected in review" });
      toast(accept ? `Accepted ${x.stable_id}` : `Rejected ${x.stable_id}`); P.reload();
    } catch (e: any) { toast(e.message, "error"); }
  };
  const total = props.length + d.awaiting_approval.length + d.open_decisions.length + d.proposed_links.length + d.stale_evidence.length + d.missing_criteria.length + d.cycles.length;
  return (
    <div className="daily">
      <div className="row gap">
        <h2 className="grow">Today in {P.project.key}</h2>
        <select value={range} onChange={(e) => setRange(e.target.value as any)} aria-label="Changes since">
          {P.lastVisit && <option value="visit">Since my last visit ({ago(P.lastVisit)})</option>}
          <option value="week">Last 7 days</option><option value="all">All time</option>
        </select>
      </div>
      {total === 0 && d.changed.length === 0 && <Empty title="Nothing needs you right now." />}
      {(d.awaiting_approval.length > 0 || d.open_decisions.length > 0) && (
        <section className="q"><h3>Decisions awaiting you</h3>
          {d.awaiting_approval.map((f: any) => (
            <Item key={f.id} id={f.id}><Id>{f.stable_id}</Id> {f.title} <span className="muted small">
              {f.latest_version ? `${f.changes_since} change(s) since baseline v${f.latest_version}: approve a new version?` : "never approved: review and approve v1"}</span></Item>
          ))}
          {d.open_decisions.map((x: any) => <Item key={x.id} id={x.id}><TypeTag type="decision" compact /><Id>{x.stable_id}</Id> {x.question || x.title} <span className="pill">{x.status}</span></Item>)}
        </section>
      )}
      {props.length > 0 && (
        <section className="q"><h3>Drafts to accept <span className="muted small">proposed by Claude or another agent; nothing counts until you accept it</span></h3>
          {props.map((x: any) => (
            <div key={x.id} className="q-row">
              <button className="q-item grow" onClick={() => P.select(x.id)}><TypeTag type={x.type_key} compact /><Id>{x.stable_id}</Id> {x.title}
                {x.statement && <span className="muted small"> {x.statement}</span>}{x.by_kind === "service" && <span className="pill pill-soft">Claude</span>}</button>
              <button className="btn btn-sm" onClick={() => decide(x, true)}>Accept</button>
              <button className="btn btn-sm btn-ghost" onClick={() => decide(x, false)}>Reject</button>
            </div>
          ))}
        </section>
      )}
      {d.proposed_links.length > 0 && (
        <section className="q"><h3>Proposed links <span className="muted small">inferred, not yet confirmed</span></h3>
          {d.proposed_links.map((l: any) => (
            <div key={l.id} className="q-row">
              <button className="q-item grow" onClick={() => P.selectLink(l.id)}><Id>{l.source}</Id> {l.label} <Id>{l.target}</Id> <span className="muted small">{l.rationale}</span></button>
              <button className="btn btn-sm" onClick={async () => {
                const full = await api.get<any>(`/api/links/${l.id}`);
                await api.patch(`/api/links/${l.id}`, { expected_version: full.lock_version, confidence: "confirmed", reason: "Confirmed in daily review" });
                toast("Confirmed"); P.reload();
              }}>Confirm</button>
              <button className="btn btn-sm btn-ghost" onClick={async () => { await P.deleteLink({ id: l.id, type_key: l.type_key }); toast("Dismissed (⌘Z to undo)"); }}>Dismiss</button>
            </div>
          ))}
        </section>
      )}
      {d.stale_evidence.length > 0 && (
        <section className="q"><h3>Stale or failing evidence</h3>
          {d.stale_evidence.map((s: any, i: number) => <Item key={i} id={s.criterion_id}><Id>{s.criterion}</Id> for <Id>{s.requirement}</Id> <span className={`cov cov-${s.coverage}`}>{s.coverage}</span></Item>)}
        </section>
      )}
      {d.missing_criteria.length > 0 && (
        <section className="q"><h3>Requirements without acceptance criteria</h3>
          {d.missing_criteria.map((m: any) => <Item key={m.requirement_id} id={m.requirement_id}><Id>{m.requirement}</Id> {m.title}</Item>)}
        </section>
      )}
      {d.cycles.length > 0 && <section className="q"><h3>Dependency cycles</h3>{d.cycles.map((c: string[], i: number) => <div key={i} className="q-item">{c.join(" → ")}</div>)}</section>}
      {d.open_questions.length > 0 && (
        <section className="q"><h3>Unresolved questions</h3>
          {d.open_questions.map((q: any, i: number) => <Item key={i} id={q.id}><Id>{q.stable_id}</Id> {q.question}</Item>)}
        </section>
      )}
      <section className="q"><h3>Changed records <span className="muted small">{d.changed.length}</span></h3>
        {!d.changed.length && <p className="muted small">No changes in this period.</p>}
        {d.changed.map((e: any) => (
          <Item key={e.id} id={e.target_kind === "object" ? e.target_id : undefined}>
            <span className="muted small w-time">{ago(e.created_at)}</span> {e.summary} <span className="muted small">by {e.actor}{e.reason ? ` · ${e.reason}` : ""}</span>
          </Item>
        ))}
      </section>
    </div>
  );
}

function Approvals() {
  const P = useProject();
  const features = P.objects.filter((o) => o.type_key === "feature");
  const bl = useAsync(() => api.get<{ baselines: any[] }>(`/api/projects/${P.project.id}/baselines`), [P.project.id, P.version]);
  if (!features.length) return <Empty title="No features to approve.">A specification is approved per feature.</Empty>;
  return (
    <div className="approvals">
      {features.map((f) => <FeatureApproval key={f.id} f={f} baselines={(bl.data?.baselines || []).filter((b) => b.feature_id === f.id)} reloadBaselines={bl.reload} />)}
    </div>
  );
}

function FeatureApproval({ f, baselines, reloadBaselines }: { f: any; baselines: any[]; reloadBaselines: () => void }) {
  const P = useProject();
  const { toast } = useApp();
  const rd = useAsync(() => api.get<any>(`/api/features/${f.id}/readiness`), [f.id, P.version]);
  const [reason, setReason] = useState("");
  const [open, setOpen] = useState<{ id: string; what: "export" | "diff" | "github" | "evidence" } | null>(null);
  const approve = async () => {
    try {
      const b = await api.post<any>(`/api/features/${f.id}/approve`, { reason, expected_fingerprint: rd.data.scope_fingerprint });
      toast(`Approved ${f.stable_id} baseline v${b.version_no}`); setReason(""); reloadBaselines(); P.reload(); setOpen({ id: b.id, what: "export" });
    } catch (e: any) { toast(e.message, "error"); rd.reload(); }
  };
  return (
    <section className="feature-approval">
      <div className="row gap"><TypeTag type="feature" /><Id>{f.stable_id}</Id><h2 className="grow">{f.title}</h2></div>
      {rd.loading && !rd.data ? <Loading /> : rd.error ? <ErrorBox error={rd.error} /> : (
        <div className="readiness">
          <div className="small">Specification scope: <b>{rd.data.object_count}</b> objects, <b>{rd.data.link_count}</b> relationships.
            {rd.data.latest_baseline && <> Latest: baseline v{rd.data.latest_baseline.version_no}{rd.data.unchanged_since_latest ? " (unchanged since)" : " (draft has changed since)"}.</>}</div>
          {rd.data.problems.map((p: string, i: number) => <div key={i} className="banner error small">{p}</div>)}
          {rd.data.warnings.map((p: string, i: number) => <div key={i} className="banner warn small">{p}</div>)}
          {!rd.data.unchanged_since_latest && (
            <form className="approve-form" onSubmit={(e) => { e.preventDefault(); approve(); }}>
              <input required placeholder={`Why approve ${rd.data.latest_baseline ? "v" + (rd.data.latest_baseline.version_no + 1) : "v1"}? (recorded with the baseline)`} value={reason} onChange={(e) => setReason(e.target.value)} />
              <button className="btn btn-primary" disabled={!!rd.data.problems.length || !reason.trim()} type="submit">
                Approve {rd.data.latest_baseline ? `v${rd.data.latest_baseline.version_no + 1}` : "v1"}</button>
              {rd.data.latest_baseline && <button type="button" className="btn" onClick={() => setOpen({ id: rd.data.latest_baseline.id, what: "diff" })}>Inspect diff and impact first</button>}
            </form>
          )}
          <div className="muted small">Approval pins exactly the revisions you reviewed. If anything changes before you press Approve, approval is refused and you review again.</div>
        </div>
      )}
      <div className="baselines">
        {baselines.map((b) => (
          <div key={b.id} className={`baseline ${open?.id === b.id ? "open" : ""}`}>
            <div className="row gap wrap">
              <b>v{b.version_no}</b><span className="small">approved by {b.approved_by} · {new Date(b.approved_at).toLocaleString()} · “{b.reason}”</span>
              <span className="muted small">{b.object_count} objects · {b.evidence_count} evidence · sha256 <code>{b.content_sha256.slice(0, 12)}</code></span>
              <span className="grow" />
              {(["export", "diff", "github", "evidence"] as const).map((w) => (
                <button key={w} className={`btn btn-sm ${open?.id === b.id && open?.what === w ? "on" : ""}`} onClick={() => setOpen(open?.id === b.id && open?.what === w ? null : { id: b.id, what: w })}>
                  {w === "export" ? "Export" : w === "diff" ? "Diff vs draft" : w === "github" ? "GitHub request preview" : "Import evidence"}
                </button>
              ))}
            </div>
            {open?.id === b.id && open?.what === "export" && <ExportPanel b={b} />}
            {open?.id === b.id && open?.what === "diff" && <DiffPanel b={b} />}
            {open?.id === b.id && open?.what === "github" && <GithubPanel b={b} />}
            {open?.id === b.id && open?.what === "evidence" && <EvidencePanel b={b} onDone={() => { reloadBaselines(); P.reload(); }} />}
          </div>
        ))}
      </div>
    </section>
  );
}

function ExportPanel({ b }: { b: any }) {
  const ex = useAsync(() => api.get<any>(`/api/baselines/${b.id}/export`), [b.id]);
  const [fmt, setFmt] = useState<"md" | "json">("md");
  if (ex.error) return <ErrorBox error={ex.error} />;
  if (!ex.data) return <Loading label="Regenerating from the pinned revisions" />;
  const d = ex.data;
  return (
    <div className="panel">
      <div className="row gap wrap">
        <span className={`pill ${d.reproduced ? "pill-ok" : "pill-error"}`}>{d.reproduced ? "Reproduced: regenerated JSON matches the SHA-256 recorded at approval" : "Mismatch with the recorded hash"}</span>
        <span className={`pill ${d.schema_errors.length ? "pill-error" : "pill-ok"}`}>{d.schema_errors.length ? `${d.schema_errors.length} schema errors` : `Valid against ${d.schema_id}`}</span>
        <span className="grow" />
        <div className="tabs inline"><button className={`tab ${fmt === "md" ? "active" : ""}`} onClick={() => setFmt("md")}>Markdown</button><button className={`tab ${fmt === "json" ? "active" : ""}`} onClick={() => setFmt("json")}>JSON</button></div>
        <button className="btn btn-sm" onClick={() => download(d.filename + ".md", d.markdown, "text/markdown")}>Download .md</button>
        <button className="btn btn-sm" onClick={() => download(d.filename + ".json", d.json, "application/json")}>Download .json</button>
        <a className="btn btn-sm btn-ghost" href="/api/schemas/approved-spec.v1" target="_blank" rel="noreferrer">JSON Schema</a>
      </div>
      {d.schema_errors.length > 0 && <ul className="small">{d.schema_errors.map((e: string, i: number) => <li key={i}>{e}</li>)}</ul>}
      <pre className={`md ${fmt}`}>{fmt === "md" ? d.markdown : d.json}</pre>
    </div>
  );
}

function DiffPanel({ b }: { b: any }) {
  const P = useProject();
  const d = useAsync(() => api.get<any>(`/api/baselines/${b.id}/diff?against=current`), [b.id, P.version]);
  if (d.error) return <ErrorBox error={d.error} />;
  if (!d.data) return <Loading label="Comparing" />;
  const x = d.data;
  return (
    <div className="panel">
      <div className="small">Baseline v{x.from.version_no} → current draft: <b>{x.summary.added}</b> added, <b>{x.summary.changed}</b> changed, <b>{x.summary.removed}</b> removed, <b>{x.summary.links_changed}</b> relationship changes. Baseline v{x.from.version_no} itself is immutable.</div>
      {!x.objects.length && !x.links.length && <p className="muted small">The draft matches this baseline.</p>}
      {x.objects.map((o: any) => (
        <div key={o.object_id} className={`diff-obj d-${o.change}`}>
          <button className="linkish" onClick={() => P.select(o.object_id)}><span className="pill">{o.change}</span> <Id>{o.stable_id}</Id> {o.title}</button>
          {o.change === "changed" && <span className="muted small"> rev {o.from_revision} → {o.to_revision}</span>}
          {o.fields.map((fl: any) => (
            <div key={fl.field} className="revdiff"><div className="muted small">{fl.field}</div><div className="del">{fl.old || "∅"}</div><div className="ins">{fl.new || "∅"}</div></div>
          ))}
        </div>
      ))}
      {x.links.map((l: any) => <div key={l.link_id} className={`diff-link d-${l.change}`}><span className="pill">{l.change}</span> {l.text}</div>)}
      {x.evidence_made_stale.length > 0 && (
        <div className="banner warn small">Downstream impact: {x.evidence_made_stale.length} evidence record(s) for v{x.from.version_no} cover requirements or criteria that changed. They stay attached to v{x.from.version_no} and will not count as current coverage:
          {x.evidence_made_stale.map((e: any) => <div key={e.id}>{e.requirement_stable_id} / {e.criterion_stable_id}: {e.outcome} at <code>{e.commit_sha.slice(0, 8)}</code>{e.simulated ? " (simulated)" : ""}</div>)}</div>
      )}
    </div>
  );
}

function GithubPanel({ b }: { b: any }) {
  const g = useAsync(() => api.get<any>(`/api/baselines/${b.id}/github-preview`), [b.id]);
  if (g.error) return <ErrorBox error={g.error} />;
  if (!g.data) return <Loading />;
  const x = g.data;
  return (
    <div className="panel">
      <div className="banner info small">{x.note}</div>
      <div className="small">Template: <code>{x.template_source.repository}/{x.template_source.path}</code> (observed at {x.template_source.observed_commit}) · labels {x.labels.map((l: string) => <code key={l}>{l} </code>)}</div>
      {x.missing_fields.length > 0
        ? <div className="banner warn small">Missing, and deliberately not invented: {x.missing_fields.join(", ")}. The intake importer would reject this request until you fill them in on GitHub.</div>
        : <div className="banner ok small">All thirteen required sections have content.</div>}
      <div className="row gap"><b>{x.title}</b><span className="grow" /><button className="btn btn-sm" onClick={() => navigator.clipboard?.writeText(x.body)}>Copy body</button>
        <button className="btn btn-sm" onClick={() => download("engineering-request-preview.md", `# ${x.title}\n\n${x.body}`, "text/markdown")}>Download</button></div>
      <pre className="md">{x.body}</pre>
    </div>
  );
}

function EvidencePanel({ b, onDone }: { b: any; onDone: () => void }) {
  const { toast } = useApp();
  const P = useProject();
  const [text, setText] = useState("");
  const [result, setResult] = useState<any>(null);
  const [err, setErr] = useState<any>(null);
  const example = async () => {
    const ex = await api.get<any>(`/api/baselines/${b.id}/export`);
    const spec = JSON.parse(ex.json);
    const results = spec.requirements.flatMap((r: any) => r.acceptance_criteria.map((c: any) => ({
      criterion_id: c.id, requirement_id: r.id, outcome: "passed",
      tests: (c.expected_tests.length ? c.expected_tests : ["TEST-000"]).map((t: string) => ({ name: `${t} (simulated)`, outcome: "passed", ...(t !== "TEST-000" ? { test_id: t } : {}) })),
      limitations: "SIMULATED: no test was run. Example of the import format only.",
    })));
    setText(JSON.stringify({ $schema: "explorer.evidence/v1", baseline_id: b.id, repository: "eindbaas-ops/cortex", commit: "0000000",
      review_status: "unreviewed", simulated: true, source_label: "Example evidence (simulated)", results }, null, 2));
  };
  const run = async () => {
    setErr(null); setResult(null);
    try { const payload = JSON.parse(text); const r = await api.post<any>(`/api/evidence/import`, payload); setResult(r); toast(`${r.created} new, ${r.unchanged} already recorded`); onDone(); }
    catch (e: any) { setErr(e instanceof SyntaxError ? { message: "Not valid JSON." } : e); }
  };
  return (
    <div className="panel">
      <div className="small muted">Paste structured results (<a href="/api/schemas/evidence.v1" target="_blank" rel="noreferrer">explorer.evidence/v1</a>). Unknown or mismatched IDs reject the whole import. Importing the same results again creates nothing new.</div>
      <textarea className="code" rows={10} value={text} onChange={(e) => setText(e.target.value)} placeholder='{"$schema": "explorer.evidence/v1", "baseline_id": "…", …}' />
      <div className="row gap"><button className="btn btn-sm" onClick={example}>Insert example (simulated)</button><button className="btn btn-sm btn-primary" disabled={!text.trim()} onClick={run}>Import</button></div>
      {err && <ErrorBox error={err} />}
      {result && <div className="banner ok small">Created {result.created}, unchanged {result.unchanged}, attributed to baseline v{result.baseline_version}. {result.note}</div>}
    </div>
  );
}
