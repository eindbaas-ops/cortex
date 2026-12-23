import React, { useEffect, useMemo, useState } from "react";
import { api, ApiError, type ObjDetail } from "./api";
import { useProject } from "./Project";
import { ago, Empty, ErrorBox, href, Id, Kbd, Loading, navigate, Status, TypeTag, useApp } from "./util";

const LABELS: Record<string, string> = {
  as_a: "As a", i_want: "I want", so_that: "So that", main_path: "Main path", alternatives: "Alternatives",
  failures: "Failure cases", current_process: "Current process", target_repository: "Target repository",
  base_revision: "Base revision", logical_id: "Logical ID", data_type: "Data type", open_questions: "Open questions",
  competing_explanations: "Competing explanations", evidence_gaps: "Evidence gaps", input_contract: "Input contract",
  output_contract: "Output contract", owning_system: "Owning system",
};
const label = (k: string) => LABELS[k] || k.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());

export function Inspector() {
  const P = useProject();
  if (!P.sel) return <div className="inspector-body"><Empty title="Nothing selected">Select an object or a relationship on the map, in a grid or from search to see its definition, links and history. <Kbd>⌘K</Kbd></Empty></div>;
  if (P.sel.kind === "link") return <LinkInspector id={P.sel.id} />;
  return <ObjectInspector id={P.sel.id} />;
}

function useDetail(id: string, version: number) {
  const [d, setD] = useState<ObjDetail | null>(null);
  const [err, setErr] = useState<any>(null);
  const [tick, setTick] = useState(0);
  useEffect(() => {
    let live = true;
    setErr(null);
    api.get<ObjDetail>(`/api/objects/${id}`).then((x) => live && setD(x), (e) => live && setErr(e));
    return () => { live = false; };
  }, [id, version, tick]);
  return { d, err, reload: () => setTick((t) => t + 1), setD };
}

const VERDICT: Record<string, [string, string]> = {
  valid: ["follows", "pill-ok"], invalid: ["does not follow", "pill-warn"], premises_inconsistent: ["premises contradict each other", "pill-warn"],
  undecided: ["undecided", ""], unchecked: ["not checked", ""],
};

function ArgumentCheck({ d, onDone }: { d: any; onDone: () => void }) {
  const { toast } = useApp();
  const [busy, setBusy] = useState(false);
  const a = d.attributes;
  const [label, cls] = VERDICT[a.verdict] || [a.verdict, ""];
  const cm = a.countermodel || {};
  return (
    <div className="card pad col gap small argument-check">
      <div className="row gap"><b>Logic</b><span className={`pill ${cls}`}>{label}</span><span className="muted">{a.checker} · {ago(a.checked_at)}</span>
        <button className="btn btn-sm" disabled={busy} onClick={async () => {
          setBusy(true);
          try { const r = await api.post<any>(`/api/objects/${d.id}/recheck`); toast(`Checked again: ${(VERDICT[r.check.verdict] || [r.check.verdict])[0]}`); onDone(); }
          catch (e: any) { toast(e.message, "error"); }
          setBusy(false);
        }}>Check again</button></div>
      {(a.premises || []).map((f: string, i: number) => <div key={i}><span className="muted">{i + 1}.</span> <code>{f}</code></div>)}
      {a.conclusion && <div><span className="muted">∴</span> <code>{a.conclusion}</code></div>}
      <div>{a.explanation}</div>
      {cm.facts?.length > 0 && <div><b>Countermodel</b> {cm.things?.length ? `things ${cm.things.join(", ")}; ` : ""}
        {Object.entries(cm.individuals || {}).map(([k, v]) => `${k} = ${v}`).join(", ")}
        <ul>{cm.facts.map((f: string, i: number) => <li key={i}><code>{f}</code></li>)}</ul></div>}
      {a.symbols && <div className="muted pre-wrap">{a.symbols}</div>}
    </div>
  );
}

function DraftWithClaude({ d }: { d: any }) {
  const P = useProject();
  const { toast, session } = useApp();
  const [focus, setFocus] = useState("");
  const [busy, setBusy] = useState(false);
  const [res, setRes] = useState<any>(null);
  if (!session.llm || session.llm.provider === "off") return null;
  const go = async () => {
    setBusy(true); setRes(null);
    try {
      const r = await api.post<any>(`/api/projects/${P.project.id}/objects/${d.id}/assist/draft-requirements`, { focus });
      setRes(r); toast(`Claude proposed ${r.proposed.length} requirement${r.proposed.length === 1 ? "" : "s"}. Accept or reject them in Review.`);
      await P.reload();
    } catch (e: any) { toast(e.message, "error"); }
    setBusy(false);
  };
  return (
    <div className="card pad col gap small draft-claude">
      <div className="row gap"><input className="grow" placeholder="Focus (optional), e.g. pairing and sessions" value={focus} onChange={(e) => setFocus(e.target.value)} />
        <button className="btn btn-primary btn-sm" onClick={go} disabled={busy} title={session.llm.billing || ""}>{busy ? "Claude is reading the code…" : "Draft requirements with Claude"}</button></div>
      {busy && <div className="muted">This reads the component's code and can take a minute or two.</div>}
      {res && <div>
        <div>Proposed: {res.proposed.map((x: any) => <a key={x.id} className="pill pill-soft" href={href(P.project.id, "map", { sel: x.id })}>{x.stable_id} {x.title}</a>)}</div>
        {res.open_questions?.length > 0 && <div><b>Open questions</b><ul>{res.open_questions.map((q: string, i: number) => <li key={i}>{q}</li>)}</ul></div>}
        <div className="muted">Read {res.code_read.length} file{res.code_read.length === 1 ? "" : "s"} · {res.llm?.model} · {res.llm?.seconds}s. Nothing is accepted until you accept it.</div>
      </div>}
    </div>
  );
}

function FieldEditor({ name, schema, value, onChange }: { name: string; schema: any; value: any; onChange: (v: any) => void }) {
  if (schema?.enum) return (
    <select value={value || ""} onChange={(e) => onChange(e.target.value || null)}>
      <option value="">—</option>{schema.enum.map((x: string) => <option key={x} value={x}>{x.replace(/_/g, " ")}</option>)}
    </select>
  );
  if (schema?.type === "boolean") return <input type="checkbox" checked={!!value} onChange={(e) => onChange(e.target.checked)} />;
  if (schema?.type === "array") return (
    <textarea rows={Math.max(2, (value || []).length + 1)} value={(value || []).join("\n")} placeholder="One item per line"
      onChange={(e) => onChange(e.target.value.split("\n").filter((x, i, a) => x.trim() || i < a.length - 1))} />
  );
  const v = value || "";
  return v.length > 60 || ["statement", "problem", "outcome", "passage", "framing", "description", "given", "when", "then", "reason"].includes(name)
    ? <textarea rows={Math.min(8, Math.max(2, Math.ceil(v.length / 48)))} value={v} onChange={(e) => onChange(e.target.value)} />
    : <input value={v} onChange={(e) => onChange(e.target.value)} />;
}

function ObjectInspector({ id }: { id: string }) {
  const { typeOf, registry, toast } = useApp();
  const P = useProject();
  const { d, err, reload, setD } = useDetail(id, P.version);
  const [draft, setDraft] = useState<{ title?: string; status?: string; owner_label?: string; attributes: Record<string, any> }>({ attributes: {} });
  const [conflict, setConflict] = useState<{ message: string; theirs: any } | null>(null);
  const [tab, setTab] = useState<"definition" | "links" | "history">("definition");
  const [impact, setImpact] = useState<any>(null);
  const [confirmRetire, setConfirmRetire] = useState(false);
  useEffect(() => { setDraft({ attributes: {} }); setConflict(null); setImpact(null); setConfirmRetire(false); }, [id]);
  const dirty = draft.title !== undefined || draft.status !== undefined || draft.owner_label !== undefined || Object.keys(draft.attributes).length > 0;

  const save = async (force?: number) => {
    if (!d) return;
    const changes: any = {};
    if (draft.title !== undefined) changes.title = draft.title;
    if (draft.status !== undefined) changes.status = draft.status;
    if (draft.owner_label !== undefined) changes.owner_label = draft.owner_label;
    if (Object.keys(draft.attributes).length) changes.attributes = draft.attributes;
    try {
      const updated = await P.patchObject({ id: d.id, lock_version: force ?? d.lock_version, stable_id: d.stable_id }, changes);
      if (updated?.id === d.id) setD(updated);
      setDraft({ attributes: {} }); setConflict(null); toast(`Saved ${d.stable_id}`);
    } catch (e: any) {
      if (e instanceof ApiError && e.code === "edit_conflict") setConflict({ message: e.message, theirs: e.detail?.current });
      else toast(e.message, "error");
    }
  };
  useEffect(() => {
    const f = (e: KeyboardEvent) => { if ((e.metaKey || e.ctrlKey) && e.key === "s") { e.preventDefault(); if (dirty) save(); } };
    window.addEventListener("keydown", f);
    return () => window.removeEventListener("keydown", f);
  });

  if (err) return <div className="inspector-body"><ErrorBox error={err} /></div>;
  if (!d || d.id !== id) return <div className="inspector-body"><Loading /></div>;
  const t = typeOf(d.type_key)!;
  const val = (k: string) => (k in draft.attributes ? draft.attributes[k] : d.attributes[k]);
  const setAttr = (k: string, v: any) => setDraft((x) => ({ ...x, attributes: { ...x.attributes, [k]: v } }));
  const fields = [...t.fields, ...["open_questions", "reason", "description"].filter((k) => !t.fields.includes(k))];
  const groups = d.links.reduce((acc: Record<string, typeof d.links>, l) => { (acc[l.label] ||= []).push(l); return acc; }, {});
  const criteria = d.links.filter((l) => l.type_key === "demonstrates" && l.direction === "in");

  const loadImpact = async () => { try { setImpact(await api.get(`/api/objects/${d.id}/impact`)); } catch (e: any) { toast(e.message, "error"); } };
  const retire = async () => {
    try {
      await api.post(`/api/objects/${d.id}/retire`, { expected_version: d.lock_version, reason: "Retired from inspector" });
      P.pushUndo({ label: `retire ${d.stable_id}`, undo: async () => { await api.post(`/api/objects/${d.id}/restore`); } });
      toast(`Retired ${d.stable_id} (⌘Z to undo)`); P.select(null); await P.reload();
    } catch (e: any) { toast(e.message, "error"); }
  };

  return (
    <div className="inspector-body">
      <div className="insp-head">
        <div className="row gap wrap">
          <TypeTag type={d.type_key} /><Id>{d.stable_id}</Id><span className="muted small">rev {d.revision_no}</span>
          {d.design_state === "observed" ? <span className="pill">observed</span> : <span className="pill pill-soft">intended</span>}
          {d.attributes.illustrative && <span className="pill pill-example">illustrative</span>}
          {d.visibility === "private" && <span className="pill">private</span>}
        </div>
        <textarea className="title-input" rows={Math.max(1, Math.ceil((draft.title ?? d.title).length / 34))} value={draft.title ?? d.title} onChange={(e) => setDraft({ ...draft, title: e.target.value })} aria-label="Title" />
        <div className="row gap small wrap">
          <label>Status <select value={draft.status ?? d.status} onChange={(e) => setDraft({ ...draft, status: e.target.value })}>
            {["draft", "proposed", "open", "resolved"].map((s) => <option key={s}>{s}</option>)}
          </select></label>
          <label>Owner <input className="w-sm" value={draft.owner_label ?? d.owner_label} placeholder="who" onChange={(e) => setDraft({ ...draft, owner_label: e.target.value })} /></label>
          <span className="muted">edited {ago(d.updated_at)}{d.updated_by ? ` by ${d.updated_by}` : ""}</span>
        </div>
        {d.type_key === "argument" && <ArgumentCheck d={d} onDone={() => { reload(); P.reload(); }} />}
        {d.type_key === "service" && d.design_state === "observed" && d.attributes.code_ref?.root && P.project.role === "owner" && <DraftWithClaude d={d} />}
        {(d.type_key === "db_column" || d.type_key === "db_table") && d.attributes.logical_id && (
          <div className="row gap small"><code className="muted">{d.attributes.logical_id}</code>
            <button className="btn btn-sm" onClick={() => navigate(href(P.project.id, "data", { sel: d.id, col: d.attributes.logical_id }))}>Show in data model →</button></div>
        )}
      </div>
      {conflict && (
        <div className="banner conflict" role="alert">
          <div><b>Edit conflict.</b> {conflict.message}</div>
          <div className="row gap">
            <button className="btn btn-sm" onClick={() => { setDraft({ attributes: {} }); setConflict(null); reload(); P.reload(); }}>Discard mine, load theirs</button>
            <button className="btn btn-sm btn-primary" onClick={() => save(conflict.theirs?.lock_version)}>Apply mine on top</button>
          </div>
          <div className="small muted">Either way nothing is lost: every saved version stays in History.</div>
        </div>
      )}
      {dirty && !conflict && (
        <div className="savebar"><span>Unsaved changes</span>
          <button className="btn btn-sm" onClick={() => setDraft({ attributes: {} })}>Discard</button>
          <button className="btn btn-sm btn-primary" onClick={() => save()}>Save <Kbd>⌘S</Kbd></button></div>
      )}
      <div className="tabs" role="tablist">
        {(["definition", "links", "history"] as const).map((k) => (
          <button key={k} role="tab" aria-selected={tab === k} className={`tab ${tab === k ? "active" : ""}`} onClick={() => setTab(k)}>
            {k === "definition" ? "Definition" : k === "links" ? `Links (${d.links.length})` : `History (${d.revisions.length})`}
          </button>
        ))}
      </div>

      {tab === "definition" && (
        <div className="insp-section">
          {fields.map((k) => (
            <div key={k} className={`field ${k in draft.attributes ? "changed" : ""}`}>
              <label>{label(k)}</label>
              <FieldEditor name={k} schema={t.properties[k]} value={val(k)} onChange={(v) => setAttr(k, v)} />
            </div>
          ))}
          {d.type_key === "requirement" && <CriteriaBlock d={d} criteria={criteria} />}
          <div className="field"><label>Sources</label>
            {d.source_refs.length ? d.source_refs.map((s, i) => (
              <div key={i} className="srcref"><span className="pill">{s.system}</span> <code>{s.external_id}</code>{s.version && <> · rev <b>{s.version}</b></>}
                {s.url && <> · <a href={s.url} target="_blank" rel="noreferrer">open</a></>}{s.note && <div className="muted small">{s.note}</div>}</div>
            )) : <span className="muted small">No source references.</span>}
            <SourceRefAdd id={d.id} onAdded={reload} />
          </div>
          {d.evidence.length > 0 && (
            <div className="field"><label>Evidence</label>
              {d.evidence.map((e) => (
                <div key={e.id} className={`evidence ev-${e.outcome}`}>
                  <b>{e.outcome}</b> · baseline v{e.baseline_version} · rev {e.criterion_revision_no} · <code>{e.commit_sha.slice(0, 8)}</code> {e.repository}
                  <div className="small">{e.review_status.replace("_", " ")}{e.simulated && <span className="pill pill-warn">simulated</span>}</div>
                </div>
              ))}
            </div>
          )}
          {d.baselines.length > 0 && (
            <div className="field"><label>In approved baselines</label>
              {d.baselines.map((b) => <div key={b.id} className="small">{b.feature_stable_id} v{b.version_no}: pinned rev {b.revision_no}{b.revision_no !== d.revision_no && <span className="pill pill-warn">changed since</span>}</div>)}
            </div>
          )}
          <div className="field"><label>Impact</label>
            {!impact ? <button className="btn btn-sm" onClick={loadImpact}>What would a change here affect?</button> : <ImpactList impact={impact} />}
          </div>
          <div className="row gap insp-actions">
            {confirmRetire
              ? <><span className="small">Retire {d.stable_id} and its links?</span><button className="btn btn-sm btn-danger" onClick={retire}>Retire</button><button className="btn btn-sm" onClick={() => setConfirmRetire(false)}>Keep</button></>
              : <button className="btn btn-sm btn-ghost" onClick={() => setConfirmRetire(true)}>Retire…</button>}
          </div>
        </div>
      )}

      {tab === "links" && (
        <div className="insp-section">
          {!d.links.length && <p className="muted small">No relationships yet.</p>}
          {Object.entries(groups).map(([lab, ls]) => (
            <div key={lab} className="linkgroup">
              <div className="linkgroup-label">{lab}</div>
              {ls.map((l) => (
                <div key={l.id} className="linkrow">
                  <button className="linkrow-main" onClick={() => P.select(l.other_id)} title="Open">
                    <TypeTag type={l.other_type} compact /><Id>{l.other_stable_id}</Id> <span className="grow">{l.other_title}</span>
                  </button>
                  {l.confidence === "inferred" && <span className="pill pill-warn" title="Inferred, not confirmed">inferred</span>}
                  <button className="icon-btn" title="Explain this relationship" onClick={() => P.selectLink(l.id)}>ⓘ</button>
                  <button className="icon-btn" title="Remove relationship" onClick={() => P.deleteLink({ id: l.id, type_key: l.type_key })}>×</button>
                </div>
              ))}
            </div>
          ))}
          <AddLink d={d} />
        </div>
      )}

      {tab === "history" && (
        <div className="insp-section">
          {d.revisions.map((r, i) => {
            const prev = d.revisions[i + 1];
            const changes = prev ? diffRev(prev, r) : [];
            return (
              <details key={r.revision_no} className="rev" open={i === 0}>
                <summary><b>rev {r.revision_no}</b> · {r.actor} · {ago(r.created_at)} <span className="muted">{r.reason}</span></summary>
                {prev ? changes.length ? changes.map((c) => (
                  <div key={c.k} className="revdiff"><div className="muted small">{label(c.k)}</div>
                    <div className="del">{c.a || "∅"}</div><div className="ins">{c.b || "∅"}</div></div>
                )) : <div className="muted small">No content change.</div> : <div className="muted small">Created.</div>}
              </details>
            );
          })}
        </div>
      )}
    </div>
  );
}

const fmt = (v: any) => Array.isArray(v) ? v.join("\n") : v == null ? "" : String(v);
function diffRev(a: any, b: any) {
  const out: { k: string; a: string; b: string }[] = [];
  if (a.title !== b.title) out.push({ k: "title", a: a.title, b: b.title });
  if (a.status !== b.status) out.push({ k: "status", a: a.status, b: b.status });
  new Set([...Object.keys(a.attributes), ...Object.keys(b.attributes)]).forEach((k) => {
    if (JSON.stringify(a.attributes[k]) !== JSON.stringify(b.attributes[k])) out.push({ k, a: fmt(a.attributes[k]), b: fmt(b.attributes[k]) });
  });
  return out;
}

function CriteriaBlock({ d, criteria }: { d: ObjDetail; criteria: ObjDetail["links"] }) {
  const P = useProject();
  const [adding, setAdding] = useState(false);
  const [f, setF] = useState({ given: "", when: "", then: "" });
  return (
    <div className="field"><label>Acceptance criteria</label>
      {!criteria.length && <div className="banner warn small">No acceptance criterion yet. Approval needs at least one.</div>}
      {criteria.map((c) => {
        const o = P.byId.get(c.other_id);
        return (
          <button key={c.id} className="criterion" onClick={() => P.select(c.other_id)}>
            <Id>{c.other_stable_id}</Id>
            {o ? <span><b>Given</b> {o.attributes.given}, <b>when</b> {o.attributes.when}, <b>then</b> {o.attributes.then}</span> : c.other_title}
          </button>
        );
      })}
      {adding ? (
        <form className="crit-form" onSubmit={async (e) => {
          e.preventDefault();
          const me = P.byId.get(d.id);
          const position = me?.x != null && me?.y != null ? { x: me.x + 280, y: me.y + criteria.length * 120 } : undefined;
          const o = await P.createObject("criterion", `${d.stable_id} acceptance example`, { attributes: f, position, link: { type_key: "demonstrates", to: d.id, direction: "out" } });
          if (o) { setAdding(false); setF({ given: "", when: "", then: "" }); }
        }}>
          {(["given", "when", "then"] as const).map((k) => <input key={k} required placeholder={k[0].toUpperCase() + k.slice(1) + "…"} value={f[k]} onChange={(e) => setF({ ...f, [k]: e.target.value })} />)}
          <div className="row gap"><button className="btn btn-sm btn-primary" type="submit">Add criterion</button><button className="btn btn-sm" type="button" onClick={() => setAdding(false)}>Cancel</button></div>
        </form>
      ) : <button className="btn btn-sm" onClick={() => setAdding(true)}>＋ Acceptance criterion</button>}
    </div>
  );
}

function AddLink({ d }: { d: ObjDetail }) {
  const { registry, typeOf } = useApp();
  const P = useProject();
  const [dir, setDir] = useState<"out" | "in">("out");
  const options = registry.link_types.filter((lt) => (dir === "out" ? lt.source_types : lt.target_types).includes(d.type_key));
  const [type, setType] = useState("");
  const [q, setQ] = useState("");
  const lt = options.find((o) => o.key === type) || options[0];
  const candidates = useMemo(() => !lt ? [] : P.objects.filter((o) => o.id !== d.id && (dir === "out" ? lt.target_types : lt.source_types).includes(o.type_key)
    && (!q || (o.stable_id + " " + o.title).toLowerCase().includes(q.toLowerCase()))).slice(0, 8), [lt, P.objects, q, dir, d.id]);
  return (
    <div className="addlink">
      <div className="linkgroup-label">Add relationship</div>
      <div className="row gap wrap">
        <select value={dir} onChange={(e) => { setDir(e.target.value as any); setType(""); }} aria-label="Direction">
          <option value="out">{d.stable_id} …</option><option value="in">… {d.stable_id}</option>
        </select>
        <select value={lt?.key || ""} onChange={(e) => setType(e.target.value)} aria-label="Relationship">
          {options.map((o) => <option key={o.key} value={o.key}>{dir === "out" ? o.label : o.inverse_label}</option>)}
        </select>
      </div>
      {lt && <div className="muted small">{lt.description}</div>}
      <input placeholder={`Find ${lt ? (dir === "out" ? lt.target_types : lt.source_types).map((k) => typeOf(k)?.label).join(", ") : ""}…`} value={q} onChange={(e) => setQ(e.target.value)} />
      {candidates.map((o) => (
        <button key={o.id} className="linkrow-main cand" onClick={async () => {
          const l = dir === "out" ? await P.createLink(lt!.key, d.id, o.id) : await P.createLink(lt!.key, o.id, d.id);
          if (l) setQ("");
        }}><TypeTag type={o.type_key} compact /><Id>{o.stable_id}</Id> <span className="grow">{o.title}</span></button>
      ))}
    </div>
  );
}

function SourceRefAdd({ id, onAdded }: { id: string; onAdded: () => void }) {
  const { toast } = useApp();
  const [open, setOpen] = useState(false);
  const [f, setF] = useState({ system: "cortex", external_id: "", version: "", url: "" });
  if (!open) return <button className="btn btn-sm btn-ghost" onClick={() => setOpen(true)}>＋ Source reference</button>;
  return (
    <form className="row gap wrap" onSubmit={async (e) => {
      e.preventDefault();
      try { await api.post(`/api/objects/${id}/source-refs`, f); setOpen(false); onAdded(); } catch (err: any) { toast(err.message, "error"); }
    }}>
      <select value={f.system} onChange={(e) => setF({ ...f, system: e.target.value })}>
        {["composer", "cortex", "orion", "convergency", "github", "paperclip", "notion", "todoist", "other"].map((s) => <option key={s}>{s}</option>)}
      </select>
      <input required placeholder="External ID" value={f.external_id} onChange={(e) => setF({ ...f, external_id: e.target.value })} />
      <input className="w-sm" placeholder="Version" value={f.version} onChange={(e) => setF({ ...f, version: e.target.value })} />
      <button className="btn btn-sm" type="submit">Add</button>
    </form>
  );
}

export function ImpactList({ impact }: { impact: any }) {
  const P = useProject();
  const direct = impact.affected.filter((i: any) => i.direct), indirect = impact.affected.filter((i: any) => !i.direct);
  const Row = ({ i }: { i: any }) => (
    <button className="impact-row" onClick={() => P.select(i.object_id)} title={i.path.map((s: any) => s.verb).join(" → ")}>
      <TypeTag type={i.type_key} compact /><Id>{i.stable_id}</Id><span className="grow">{i.title}</span>
      {i.confirmed ? <span className="pill pill-ok">confirmed</span> : <span className="pill pill-warn">possible</span>}
      <span className="path small muted">{i.path.map((s: any) => s.verb).join(" › ")}</span>
    </button>
  );
  return (
    <div className="impact">
      <div className="small"><b>{direct.length}</b> direct · <b>{indirect.length}</b> indirect{impact.truncated && " · truncated"}</div>
      {direct.map((i: any) => <Row key={i.object_id} i={i} />)}
      {indirect.length > 0 && <div className="linkgroup-label">Indirect</div>}
      {indirect.map((i: any) => <Row key={i.object_id} i={i} />)}
      {impact.unknowns.map((u: string, n: number) => <div key={n} className="unknown small">Unknown: {u}</div>)}
    </div>
  );
}

function LinkInspector({ id }: { id: string }) {
  const P = useProject();
  const { toast } = useApp();
  const [l, setL] = useState<any>(null);
  const [err, setErr] = useState<any>(null);
  const [edit, setEdit] = useState<{ rationale?: string; evidence_note?: string }>({});
  useEffect(() => { setL(null); setEdit({}); api.get(`/api/links/${id}`).then(setL, setErr); }, [id, P.version]);
  if (err) return <div className="inspector-body"><ErrorBox error={err} /></div>;
  if (!l) return <div className="inspector-body"><Loading /></div>;
  const patch = async (changes: any, reason: string) => {
    try { await api.patch(`/api/links/${id}`, { expected_version: l.lock_version, ...changes, reason }); setEdit({}); toast("Saved"); await P.reload(); }
    catch (e: any) { toast(e.message, "error"); }
  };
  return (
    <div className="inspector-body">
      <div className="insp-head">
        <div className="row gap"><span className="pill">relationship</span><span className="muted small">rev {l.revision_no}</span>
          {l.confidence === "inferred" ? <span className="pill pill-warn">inferred</span> : <span className="pill pill-ok">confirmed</span>}</div>
        <div className="sentence">
          <button className="linkish" onClick={() => P.select(l.source.id)}><Id>{l.source.stable_id}</Id></button>{" "}
          <b>{l.link_type.label}</b>{" "}
          <button className="linkish" onClick={() => P.select(l.target.id)}><Id>{l.target.stable_id}</Id></button>
        </div>
        <div className="muted small">Read backwards: {l.inverse_sentence}</div>
      </div>
      <div className="insp-section">
        <div className="field"><label>Direction</label><div className="small">From <b>{l.source.title}</b> ({l.source.type_key}) to <b>{l.target.title}</b> ({l.target.type_key}).</div></div>
        <div className="field"><label>Meaning</label><div className="small">{l.link_type.description}</div></div>
        <div className="field"><label>Status</label>
          <div className="small">{l.confidence === "inferred" ? "Inferred: proposed, not confirmed by a person. Treated as a possible effect in impact analysis." : "Confirmed by a person."}</div>
          {l.confidence === "inferred"
            ? <button className="btn btn-sm btn-primary" onClick={() => patch({ confidence: "confirmed" }, "Confirmed")}>Confirm relationship</button>
            : <button className="btn btn-sm btn-ghost" onClick={() => patch({ confidence: "inferred" }, "Marked as inferred")}>Mark as inferred</button>}
        </div>
        <div className="field"><label>Rationale</label>
          <textarea rows={2} value={edit.rationale ?? l.rationale} onChange={(e) => setEdit({ ...edit, rationale: e.target.value })} /></div>
        <div className="field"><label>Evidence</label>
          <textarea rows={2} placeholder="How do we know?" value={edit.evidence_note ?? l.evidence_note} onChange={(e) => setEdit({ ...edit, evidence_note: e.target.value })} /></div>
        {(edit.rationale !== undefined || edit.evidence_note !== undefined) && <div className="savebar"><span>Unsaved</span><button className="btn btn-sm btn-primary" onClick={() => patch(edit, "Edited")}>Save</button></div>}
        <div className="field"><label>In approved baselines</label>
          {l.baselines.length ? l.baselines.map((b: any, i: number) => <div key={i} className="small">{b.feature} v{b.version_no}</div>) : <span className="muted small">Not yet approved.</span>}</div>
        <div className="field"><label>History</label>
          {l.revisions.map((r: any) => <div key={r.revision_no} className="small">rev {r.revision_no} · {r.actor} · {ago(r.created_at)} · {r.confidence}{r.retired ? " · removed" : ""} <span className="muted">{r.reason}</span></div>)}</div>
        <button className="btn btn-sm btn-ghost" onClick={async () => { await P.deleteLink({ id: l.id, type_key: l.type_key }); P.selectLink(null); }}>Remove relationship</button>
      </div>
    </div>
  );
}
