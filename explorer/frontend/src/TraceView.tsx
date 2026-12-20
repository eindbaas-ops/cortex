import React, { useEffect, useState } from "react";
import { api } from "./api";
import { ImpactList } from "./Inspector";
import { useProject } from "./Project";
import { Empty, ErrorBox, Id, Loading, TypeTag, useAsync } from "./util";

export function TraceView() {
  const P = useProject();
  const cov = useAsync(() => api.get<any>(`/api/projects/${P.project.id}/coverage`), [P.project.id, P.version]);
  const impactId = P.params.get("impact") || (P.sel?.kind === "object" ? P.sel.id : null);
  const [impact, setImpact] = useState<any>(null);
  const [chain, setChain] = useState<any>(null);
  useEffect(() => {
    setImpact(null);
    if (impactId) api.get(`/api/objects/${impactId}/impact`).then(setImpact).catch(() => setImpact(null));
    setChain(null);
    const o = impactId ? P.byId.get(impactId) : null;
    if (o && o.type_key === "requirement") api.get(`/api/projects/${P.project.id}/trace-chain/${o.stable_id}`).then(setChain).catch(() => setChain(null));
  }, [impactId, P.version]); // eslint-disable-line react-hooks/exhaustive-deps
  const derives = (rid: string) => P.links.filter((l) => l.source_id === rid && (l.type_key === "derives_from" || l.type_key === "requested_by")).map((l) => P.byId.get(l.target_id)!).filter(Boolean);
  const Chip = ({ o, cls = "" }: { o: { id: string; stable_id: string; title?: string }; cls?: string }) => (
    <button className={`chip ${cls} ${P.sel?.kind === "object" && P.sel.id === o.id ? "on" : ""}`} onClick={() => P.select(o.id)} title={o.title}>{o.stable_id}</button>
  );
  if (cov.error) return <div className="pad"><ErrorBox error={cov.error} onRetry={cov.reload} /></div>;
  if (!cov.data) return <div className="pad"><Loading label="Building matrix" /></div>;
  const reqs = cov.data.requirements;
  const sel = impactId ? P.byId.get(impactId) : null;
  return (
    <div className="traceview">
      <div className="toolbar"><div className="tb-group"><b>Traceability</b><span className="muted small">Every requirement from its origin to the data it needs and the evidence that it works. Empty cells are gaps.</span></div></div>
      <div className="trace-split">
        <div className="table-wrap">
          {!reqs.length ? <Empty title="No requirements yet." /> : (
            <table className="grid matrix">
              <thead><tr><th>Requirement</th><th>Derives from</th><th>Acceptance criteria</th><th>Tests</th><th>Implemented by</th><th>Data</th><th>Evidence</th></tr></thead>
              <tbody>
                {reqs.map((r: any) => {
                  const crit = r.criteria, tests = crit.flatMap((c: any) => c.tests), ds = derives(r.id);
                  return (
                    <tr key={r.id} className={P.sel?.kind === "object" && P.sel.id === r.id ? "selected" : ""}>
                      <td onClick={() => P.select(r.id)} className="clickable"><Id>{r.stable_id}</Id> {r.title}</td>
                      <td className={ds.length ? "" : "gap"}>{ds.map((o) => <Chip key={o.id} o={o} />)}{!ds.length && "gap"}</td>
                      <td className={crit.length ? "" : "gap"}>{crit.map((c: any) => <Chip key={c.id} o={c} />)}{!crit.length && "gap"}</td>
                      <td className={tests.length ? "" : "gap"}>{tests.map((t: any) => <Chip key={t.id} o={t} />)}{!tests.length && "gap"}</td>
                      <td className={r.services.length ? "" : "gap"}>{r.services.map((s: any) => <Chip key={s.id} o={s} />)}{!r.services.length && "gap"}</td>
                      <td className={r.data.length ? "" : "soft-gap"}>{r.data.map((d: any) => <Chip key={d.id} o={d} cls="data" />)}{!r.data.length && <span className="muted">none</span>}</td>
                      <td className={crit.some((c: any) => c.coverage === "passed" || c.coverage === "simulated_pass") ? "" : "gap"}>
                        {crit.map((c: any) => <span key={c.id} className={`cov cov-${c.coverage}`} title={c.stable_id}>{c.stable_id.replace("AC-", "")}: {c.coverage.replace("_", " ")}</span>)}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          )}
          <p className="muted small pad-sm">{cov.data.note}</p>
        </div>
        <div className="impact-panel">
          <div className="linkgroup-label">Impact of a change</div>
          {!sel ? <p className="muted small">Select any object (try a column such as <b>research_proposals.source_revision</b>) to see what a change to it would affect, and how we know.</p> : (
            <>
              <div className="row gap"><TypeTag type={sel.type_key} /><Id>{sel.stable_id}</Id> <b>{sel.title}</b></div>
              {chain && (
                <div className="chain">
                  <div className="linkgroup-label">End-to-end trace · {chain.passed} of {chain.total}</div>
                  <ul className="checks">{chain.checks.map((c: any) => <li key={c.step} className={c.passed ? "ok" : "no"}><span aria-hidden>{c.passed ? "✓" : "○"}</span> {c.label}<div className="muted small">{c.detail}</div></li>)}</ul>
                  <p className="muted small">Each step is a link between objects that already exist: the source, the column, the test and the approved specification are the same records everywhere, never copies.</p>
                </div>
              )}
              {impact ? <ImpactList impact={impact} /> : <Loading />}
            </>
          )}
        </div>
      </div>
    </div>
  );
}
