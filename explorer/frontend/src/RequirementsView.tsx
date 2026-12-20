import React, { useEffect, useMemo, useState } from "react";
import { api, type Obj } from "./api";
import { useProject } from "./Project";
import { Empty, Id, TypeTag, useApp, Status } from "./util";

const COVERAGE_LABEL: Record<string, string> = {
  passed: "passed", simulated_pass: "simulated pass", failing: "failing", stale: "stale", no_evidence: "no evidence",
};

function InlineText({ o, field, multiline }: { o: Obj; field: string; multiline?: boolean }) {
  const P = useProject();
  const { toast } = useApp();
  const current = field === "title" ? o.title : (o.attributes[field] || "");
  const [v, setV] = useState(current);
  useEffect(() => setV(current), [current]);
  const commit = async () => {
    if (v === current) return;
    try { await P.patchObject(o, field === "title" ? { title: v } : { attributes: { [field]: v } }, "Edited in requirements grid"); toast(`Saved ${o.stable_id}`); }
    catch (e: any) { toast(e.code === "edit_conflict" ? `${e.message} Reload to see their version.` : e.message, "error"); setV(current); }
  };
  const props = { className: "cell-edit", value: v, onChange: (e: any) => setV(e.target.value), onBlur: commit,
    onKeyDown: (e: any) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); (e.target as HTMLElement).blur(); } if (e.key === "Escape") { setV(current); } },
    onClick: (e: any) => e.stopPropagation(), "aria-label": `${o.stable_id} ${field}` };
  return multiline ? <textarea rows={1} {...props} /> : <input {...props} />;
}

export function RequirementsView() {
  const P = useProject();
  const [cov, setCov] = useState<any>(null);
  const [adding, setAdding] = useState<{ feature: string; title: string; statement: string } | null>(null);
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set());
  useEffect(() => { api.get(`/api/projects/${P.project.id}/coverage`).then(setCov).catch(() => {}); }, [P.version, P.project.id]);
  const covByCrit = useMemo(() => {
    const m = new Map<string, string>();
    cov?.requirements.forEach((r: any) => r.criteria.forEach((c: any) => m.set(c.id, c.coverage)));
    return m;
  }, [cov]);

  const L = P.links;
  const src = (t: string, target: string) => L.filter((l) => l.type_key === t && l.target_id === target).map((l) => P.byId.get(l.source_id)!).filter(Boolean);
  const sort = (a: Obj[]) => [...a].sort((x, y) => x.stable_id.localeCompare(y.stable_id, undefined, { numeric: true }));
  const features = sort(P.objects.filter((o) => o.type_key === "feature"));
  const placed = new Set<string>();

  type Row = { o: Obj; depth: number; kids: number };
  const rows: Row[] = [];
  const pushReq = (r: Obj, depth: number) => {
    if (placed.has(r.id)) return;
    placed.add(r.id);
    const crits = sort(src("demonstrates", r.id));
    rows.push({ o: r, depth, kids: crits.length });
    if (collapsed.has(r.id)) return;
    crits.forEach((c) => {
      const tests = sort(src("verifies", c.id));
      rows.push({ o: c, depth: depth + 1, kids: tests.length });
      if (!collapsed.has(c.id)) tests.forEach((t) => rows.push({ o: t, depth: depth + 2, kids: 0 }));
    });
  };
  features.forEach((f) => {
    const stories = sort(src("part_of", f.id).filter((o) => o.type_key === "story"));
    const reqs = sort(src("part_of", f.id).filter((o) => o.type_key === "requirement"));
    rows.push({ o: f, depth: 0, kids: stories.length + reqs.length });
    if (collapsed.has(f.id)) { reqs.forEach((r) => placed.add(r.id)); return; }
    stories.forEach((s) => {
      const derived = sort(src("derives_from", s.id).filter((o) => o.type_key === "requirement"));
      rows.push({ o: s, depth: 1, kids: derived.length });
      if (!collapsed.has(s.id)) derived.forEach((r) => pushReq(r, 2));
      else derived.forEach((r) => placed.add(r.id));
    });
    reqs.forEach((r) => pushReq(r, 1));
  });
  const loose = sort(P.objects.filter((o) => o.type_key === "requirement" && !placed.has(o.id)));
  const toggle = (id: string) => setCollapsed((s) => { const n = new Set(s); n.has(id) ? n.delete(id) : n.add(id); return n; });

  const add = async () => {
    if (!adding?.title.trim()) return;
    const o = await P.createObject("requirement", adding.title, { attributes: { statement: adding.statement, kind: "functional", priority: "must" },
      link: adding.feature ? { type_key: "part_of", to: adding.feature, direction: "out" } : undefined });
    if (o) { setAdding(null); P.select(o.id); }
  };

  const line = (r: Row) => {
    const o = r.o;
    const sel = P.sel?.kind === "object" && P.sel.id === o.id;
    const detail = o.type_key === "requirement" ? <InlineText o={o} field="statement" multiline />
      : o.type_key === "criterion" ? <span className="gwt"><b>Given</b> {o.attributes.given}, <b>when</b> {o.attributes.when}, <b>then</b> {o.attributes.then}</span>
      : o.type_key === "story" ? <span>As {o.attributes.as_a}, I want {o.attributes.i_want}, so that {o.attributes.so_that}</span>
      : o.type_key === "feature" ? <span>{o.attributes.outcome}</span>
      : <span className="muted">{o.attributes.location || o.attributes.expected}</span>;
    const c = o.type_key === "criterion" ? covByCrit.get(o.id) : undefined;
    return (
      <tr key={o.id + r.depth} className={`${sel ? "selected" : ""} t-${o.type_key}`} onClick={() => P.select(o.id)} aria-selected={sel}>
        <td className="c-id" style={{ paddingLeft: 8 + r.depth * 18 }}>
          {r.kids > 0 ? <button className="twisty" onClick={(e) => { e.stopPropagation(); toggle(o.id); }} aria-label="Toggle">{collapsed.has(o.id) ? "▸" : "▾"}</button> : <span className="twisty-sp" />}
          <TypeTag type={o.type_key} compact /> <Id>{o.stable_id}</Id>
        </td>
        <td className="c-title"><InlineText o={o} field="title" /></td>
        <td className="c-detail">{detail}</td>
        <td className="c-kind small">{o.type_key === "requirement" ? `${o.attributes.priority || ""} · ${(o.attributes.kind || "").replace("_", " ")}` : ""}</td>
        <td><Status s={o.status} /></td>
        <td className="small muted">{o.revision_no}</td>
        <td>{c && <span className={`cov cov-${c}`}>{COVERAGE_LABEL[c]}</span>}
          {o.type_key === "requirement" && r.kids === 0 && <span className="cov cov-gap">no criterion</span>}</td>
      </tr>
    );
  };

  return (
    <div className="gridview">
      <div className="toolbar">
        <div className="tb-group"><b>Requirements</b><span className="muted small">Feature › story › requirement › acceptance criterion › test. Edit titles and statements in place.</span></div>
        <div className="tb-group right">
          {adding ? (
            <form className="inline-form" onSubmit={(e) => { e.preventDefault(); add(); }}>
              <select value={adding.feature} onChange={(e) => setAdding({ ...adding, feature: e.target.value })} aria-label="Feature">
                <option value="">No feature</option>{features.map((f) => <option key={f.id} value={f.id}>{f.stable_id} {f.title}</option>)}
              </select>
              <input autoFocus required placeholder="Requirement title" value={adding.title} onChange={(e) => setAdding({ ...adding, title: e.target.value })} />
              <input placeholder="Statement" value={adding.statement} onChange={(e) => setAdding({ ...adding, statement: e.target.value })} />
              <button className="btn btn-sm btn-primary" type="submit">Add</button><button className="btn btn-sm" type="button" onClick={() => setAdding(null)}>Cancel</button>
            </form>
          ) : <button className="btn btn-sm" onClick={() => setAdding({ feature: features[0]?.id || "", title: "", statement: "" })}>＋ Requirement</button>}
        </div>
      </div>
      {!rows.length && !loose.length ? <Empty title="No features or requirements yet.">Add a feature on the map, then requirements here.</Empty> : (
        <div className="table-wrap">
          <table className="grid">
            <thead><tr><th>ID</th><th>Title</th><th>Statement / criterion</th><th>Priority · kind</th><th>Status</th><th>Rev</th><th>Coverage</th></tr></thead>
            <tbody>
              {rows.map((r) => line(r))}
              {loose.length > 0 && <tr className="group-row"><td colSpan={7}>Not part of a feature</td></tr>}
              {loose.map((o) => line({ o, depth: 0, kids: src("demonstrates", o.id).length }))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
