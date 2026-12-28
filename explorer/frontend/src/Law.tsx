// Dutch and EU law: find an article, read it as it stood on a date, see how its wording changed and which decisions cite it.
import React, { useEffect, useMemo, useState } from "react";
import { api } from "./api";
import { Empty, ErrorBox, Id, Loading, navigate, useApp, useAsync } from "./util";

type Params = Record<string, string | null | undefined>;
const go = (p: Params) => {
  const q = new URLSearchParams();
  Object.entries(p).forEach(([k, v]) => v && q.set(k, v));
  return `#/law${q.toString() ? "?" + q : ""}`;
};
const day = (d?: string | null) => d ? new Date(d + "T12:00:00").toLocaleDateString("en-GB", { day: "numeric", month: "short", year: "numeric" }) : "";
const enc = encodeURIComponent;

/** Search snippets mark hits as [[word]]. */
function Marked({ text }: { text: string }) {
  return <>{text.split(/(\[\[.*?\]\])/g).map((s, i) => s.startsWith("[[") ? <mark key={i}>{s.slice(2, -2)}</mark> : s)}</>;
}

export function LawPage({ params }: { params: URLSearchParams }) {
  const ref = params.get("ref") || "", q = params.get("q") || "", on = params.get("on") || "", ecli = params.get("ecli") || "";
  const law = params.get("law") || (ref ? ref.split("/")[0] : "");
  const [text, setText] = useState(q);
  useEffect(() => setText(q), [q]);
  useEffect(() => {
    const c = document.getElementById("crumbs");
    if (c) c.textContent = "Law";
    return () => { if (c) c.textContent = ""; };
  }, []);
  const at = (d: string) => navigate(go({ ref, q, law: ref ? "" : law, ecli, on: d }));
  return (
    <div className="page law">
      <div className="row gap wrap law-head">
        <h1><a href="#/law">Law</a></h1>
        <form className="grow row" role="search" onSubmit={(e) => { e.preventDefault(); if (text.trim()) navigate(go({ q: text.trim(), on })); }}>
          <input className="grow" value={text} onChange={(e) => setText(e.target.value)} placeholder="Awb 6:7, art. 4 lid 2 Wahv, AVG 15, or words such as termijn bezwaarschrift" aria-label="Search the law" />
        </form>
        <label className="row gap small">As it stood on
          <input type="date" value={on} max="2100-01-01" onChange={(e) => (!e.target.value || e.target.value > "1800") && at(e.target.value)} /></label>
        {on ? <button className="btn btn-sm" onClick={() => at("")}>Today</button> : <span className="pill pill-soft">today</span>}
      </div>
      {ecli ? <Decision ecli={ecli} /> : q ? <Results q={q} on={on} /> : law ? <Reader key={law} law={law} refText={ref} on={on} place={params.get("place") || ""} /> : <Shelf />}
    </div>
  );
}

function Shelf() {
  const { toast } = useApp();
  const list = useAsync(() => api.get<{ laws: any[] }>("/api/law/laws"), []);
  const st = useAsync(() => api.get<any>("/api/law/status"), []);
  const [q, setQ] = useState("");
  const [found, setFound] = useState<any[] | null>(null);
  const [busy, setBusy] = useState("");
  const find = async () => {
    if (!q.trim()) return;
    setBusy("find");
    try { setFound((await api.get<any>(`/api/law/find?q=${enc(q.trim())}`)).results); } catch (e: any) { toast(e.message, "error"); }
    setBusy("");
  };
  const add = async (id: string) => {
    setBusy(id);
    try { const r = await api.post<any>("/api/law/laws", { law: id }); toast(`Added ${r.title}`); navigate(go({ law: r.id })); }
    catch (e: any) { toast(e.message, "error"); }
    setBusy("");
  };
  if (list.error) return <ErrorBox error={list.error} onRetry={list.reload} />;
  if (!list.data) return <Loading />;
  const s = st.data, have = new Set(list.data.laws.map((l) => l.id));
  return (
    <>
      <p className="lede">Dutch and EU law from the official open data, article by article and date by date.
        {s && <span className="muted"> {s.dutch_laws + s.eu_acts} laws, {s.versions_known.toLocaleString()} versions, {s.decisions.toLocaleString()} court decisions.</span>}</p>
      {list.data.laws.length === 0 && <Empty title="No laws loaded yet">Load the first set with <code>scripts/explorer law starter</code>, or add one below.</Empty>}
      <div className="law-shelf">
        {list.data.laws.map((l) => (
          <a key={l.id} className="card law-card" href={go({ law: l.id })}>
            <b>{l.abbreviations[0] || l.name}</b>{l.abbreviations[0] && <span className="small">{l.name}</span>}
            <span className="muted small">{l.system === "celex" ? "EU" : "NL"} · {l.type} · {l.versions} version{l.versions === 1 ? "" : "s"}</span>
          </a>
        ))}
      </div>
      <section className="card law-add">
        <h2>Add a law</h2>
        <form className="row gap" onSubmit={(e) => { e.preventDefault(); find(); }}>
          <input className="grow" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Words from a Dutch title, or an official number such as BWBR0005537 or 32016R0679" aria-label="Find a law to add" />
          <button className="btn" disabled={!!busy || !q.trim()}>{busy === "find" ? "Looking…" : "Find"}</button>
        </form>
        {found && !found.length && <p className="muted small">Nothing in force has these words in its title.</p>}
        {found?.map((r) => (
          <div key={r.id} className="row gap law-found"><span className="grow">{r.title} <span className="muted small">{r.type} <Id>{r.id}</Id></span></span>
            {have.has(r.id) ? <a className="btn btn-sm" href={go({ law: r.id })}>Open</a>
              : <button className="btn btn-sm" disabled={!!busy} onClick={() => add(r.id)}>{busy === r.id ? "Loading…" : "Add"}</button>}</div>
        ))}
      </section>
      {s && <p className="muted small">Sources: {s.sources.map((x: any, i: number) => <React.Fragment key={x.name}>{i ? " · " : ""}<a href={x.url} target="_blank" rel="noreferrer">{x.name}</a> ({x.licence})</React.Fragment>)}.</p>}
    </>
  );
}

function Results({ q, on }: { q: string; on: string }) {
  const r = useAsync(() => api.get<any>(`/api/law/search?q=${enc(q)}${on ? `&on=${on}` : ""}`), [q, on]);
  useEffect(() => { if (r.data?.direct && r.data.query === q) navigate(go({ ref: r.data.direct.ref, on }), true); }, [r.data, q, on]);
  if (r.error) return <ErrorBox error={r.error} onRetry={r.reload} />;
  if (!r.data || r.loading || r.data.direct) return <Loading label="Searching" />;
  const { articles, decisions, widened } = r.data;
  if (!articles.length && !decisions.length) return <Empty title="Nothing found">Only loaded laws are searched. Add a law from the <a href="#/law">Law page</a>, or try other words.</Empty>;
  return (
    <div className="law-results">
      <section>
        <h3>Articles</h3>
        {widened && <p className="muted small">Few exact matches, so looser matches follow.</p>}
        {!articles.length && <p className="muted small">None.</p>}
        {articles.map((a: any) => (
          <a key={a.ref} className="card law-hit" href={go({ ref: a.ref, on })}>
            <b>{a.label || a.heading} {a.abbreviation || a.law}</b>{a.heading && a.label && <span> · {a.heading}</span>}
            <span className="small law-serif"><Marked text={a.snippet} /></span>
          </a>
        ))}
      </section>
      <section>
        <h3>Court decisions</h3>
        {!decisions.length && <p className="muted small">None among the loaded decisions.</p>}
        {decisions.map((d: any) => (
          <a key={d.ecli} className="card law-hit" href={go({ ecli: d.ecli })}>
            <b>{d.court}</b><span className="muted small">{day(d.decided)} · {d.ecli}</span>
            <span className="small law-serif"><Marked text={d.snippet} /></span>
          </a>
        ))}
      </section>
    </div>
  );
}

function Reader({ law, refText, on, place }: { law: string; refText: string; on: string; place: string }) {
  const c = useAsync(() => api.get<any>(`/api/law/contents?law=${enc(law)}${on ? `&on=${on}` : ""}`), [law, on]);
  const [f, setF] = useState("");
  const groups = useMemo(() => {
    const out: { section: string; items: any[] }[] = [];
    const w = f.trim().toLowerCase();
    (c.data?.items || []).forEach((i: any) => {
      if (w && !`${i.label} ${i.heading} ${i.section} ${i.start}`.toLowerCase().includes(w)) return;
      if (!out.length || out[out.length - 1].section !== i.section) out.push({ section: i.section, items: [] });
      out[out.length - 1].items.push(i);
    });
    return out;
  }, [c.data, f]);
  const number = decodeURIComponent(refText.split("/")[1] || "");
  useEffect(() => { document.querySelector(".law-toc .on")?.scrollIntoView({ block: "nearest" }); }, [c.data, number]);
  if (c.error && !c.data) return <ErrorBox error={c.error} onRetry={c.reload} />;
  if (!c.data) return <Loading label="Opening the law" />;
  const L = c.data.law, seen: Record<string, number> = {};
  return (
    <div className="law-reader">
      <nav className="law-toc" aria-label="Contents">
        <div className="law-toc-head"><b>{L.name}</b><span className="muted small">{L.type} · {c.data.versions.known} versions</span>
          <input value={f} onChange={(e) => setF(e.target.value)} placeholder="Filter articles" aria-label="Filter articles" /></div>
        {groups.map((g, i) => (
          <div key={i}>{g.section && <div className="law-section">{g.section.split(" › ").slice(-1)[0]}</div>}
            {g.items.map((it) => {
              const n = seen[it.number] = (seen[it.number] || 0) + 1;
              return <a key={n + it.number} className={`law-toc-item ${it.number === number && String(n) === (place || "1") ? "on" : ""} ${it.status === "vervallen" ? "gone" : ""}`}
                href={go({ ref: `${L.id}/${enc(it.number).replace(/%3A/g, ":")}`, on, place: n > 1 ? String(n) : "" })}>
                <b>{it.kind === "artikel" ? it.number : it.label || it.number}</b> <span>{it.heading || it.start}</span></a>;
            })}</div>
        ))}
      </nav>
      {refText ? <Article refText={refText} on={on} place={place} /> : (
        <article className="law-article"><h2 className="law-title">{L.title}</h2>
          <p className="muted">In force {day(c.data.version.valid_from)}{c.data.version.valid_to ? ` to ${day(c.data.version.valid_to)}` : " until now"} · <a href={L.source_url} target="_blank" rel="noreferrer">official page ↗</a></p>
          <p>Choose an article on the left.</p></article>
      )}
    </div>
  );
}

function Part({ p }: { p: any }) {
  if (p.cells) return null;
  return <div className={`law-part ${p.label === "noot" ? "noot" : ""}`} style={{ marginLeft: p.level * 26 }}><span className="law-no">{p.label}</span><span>{p.text}</span></div>;
}

/** Text parts in order, with neighbouring table rows drawn as one table. */
function Body({ parts }: { parts: any[] }) {
  const out: React.ReactNode[] = [];
  for (let i = 0; i < parts.length; i++) {
    if (!parts[i].cells) { out.push(<Part key={i} p={parts[i]} />); continue; }
    const rows: any[] = [];
    const at = i;
    while (i < parts.length && parts[i].cells) rows.push(parts[i++]);
    i--;
    const used = rows[0].cells.map((_: any, n: number) => rows.some((r) => r.cells[n]));
    out.push(<div key={at} className="law-table"><table><tbody>{rows.map((r, n) => {
      const cells = r.cells.filter((_: any, x: number) => used[x] !== false);
      const only = cells.filter(Boolean).length === 1 && cells[0];
      return <tr key={n} className={r.head ? "head" : ""}>{only ? <td colSpan={cells.length}>{cells[0]}</td> : cells.map((c: string, x: number) => <td key={x}>{c}</td>)}</tr>;
    })}</tbody></table></div>);
  }
  return <>{out}</>;
}

function Article({ refText, on, place }: { refText: string; on: string; place: string }) {
  const { toast } = useApp();
  const a = useAsync(() => api.get<any>(`/api/law/article?ref=${enc(refText)}${on ? `&on=${on}` : ""}${place ? `&place=${place}` : ""}`), [refText, on, place]);
  const [tab, setTab] = useState("text");
  useEffect(() => setTab("text"), [refText]);
  if (a.error) return <article className="law-article"><ErrorBox error={a.error} onRetry={a.reload} /></article>;
  if (!a.data) return <article className="law-article"><Loading label="Reading" /></article>;
  const d = a.data, v = d.version, short = d.law.abbreviation || d.law.name;
  const step = (n: string | null) => n && go({ ref: `${d.law.id}/${enc(n).replace(/%3A/g, ":")}`, on });
  return (
    <article className="law-article" aria-busy={a.loading}>
      <div className="muted small">{d.section}</div>
      <div className="row gap wrap"><h2 className="law-title grow">{d.label || d.heading} {short}{d.label && d.heading && <span> · {d.heading}</span>}</h2>
        {d.previous && <a className="btn btn-sm" href={step(d.previous)!} aria-label="Previous article">←</a>}
        {d.next && <a className="btn btn-sm" href={step(d.next)!} aria-label="Next article">→</a>}</div>
      <div className="row gap wrap small law-facts">
        {d.since && <span>This wording since <b>{day(d.since)}</b>{d.published_in ? ` (${d.published_in.replace(".", " ").replace("-", ", ")})` : ""}</span>}
        <span className="muted">Version of the law: {day(v.valid_from)} {v.valid_to ? `to ${day(v.valid_to)}` : "until now"}</span>
        <a href={d.official_url} target="_blank" rel="noreferrer">Official text ↗</a>
      </div>
      {d.notes.map((n: string) => <div key={n} className="banner small law-note">{n}</div>)}
      {d.same_number && <div className="small">This number occurs {d.same_number.length} times: {d.same_number.map((s: any) => <a key={s.place} className="law-place" href={go({ ref: d.ref, on, place: String(s.place) })}>{s.section || s.heading || s.place}</a>)}</div>}
      <div className="tabs" role="tablist">
        {[["text", "Text"], ["history", "How it changed"], ["decisions", `Decisions ${d.decisions}`]].map(([k, l]) =>
          <button key={k} role="tab" aria-selected={tab === k} className={`tab ${tab === k ? "active" : ""}`} onClick={() => setTab(k)}>{l}</button>)}
      </div>
      {tab === "text" && <div className="law-serif law-text"><Body parts={d.parts} />{!d.parts.length && <p className="muted">No text: this article is empty or was repealed.</p>}</div>}
      {tab === "history" && <History refText={d.ref.split("/").slice(0, 2).join("/")} />}
      {tab === "decisions" && <Decisions refText={d.ref.split("/").slice(0, 2).join("/")} />}
      {tab === "text" && <>
        {d.links.length > 0 && <div className="small law-links"><b>Refers to</b> {d.links.map((l: any, i: number) => <a key={i} href={go({ ref: l.ref.includes("/") ? l.ref : "", law: l.ref, on })}>{l.text}</a>)}</div>}
        {d.rules.length > 0 && <div className="small"><span className="pill pill-ok">executable</span> This article already exists as rules: {d.rules.map((r: any) => <code key={r.file}>{r.file} </code>)}</div>}
        <div className="row gap wrap law-actions">
          <button className="btn btn-sm" onClick={() => navigator.clipboard.writeText(d.ref).then(() => toast(`Copied ${d.ref}`), () => toast(d.ref))} title="The name a process step or rule uses for this article">Copy reference <Id>{d.ref}</Id></button>
          <UseIn refText={d.ref} on={on} />
        </div></>}
    </article>
  );
}

function UseIn({ refText, on }: { refText: string; on: string }) {
  const { toast } = useApp();
  const home = useAsync(() => api.get<{ workspaces: any[] }>("/api/home"), []);
  const ps = (home.data?.workspaces || []).filter((w) => !w.is_example && w.role !== "viewer").flatMap((w) => w.projects);
  if (!ps.length) return null;
  const use = async (pid: string) => {
    try {
      const r = await api.post<any>(`/api/projects/${pid}/law-source`, { ref: refText, on: on || null });
      toast(r.status === "added" ? `Added to ${r.project} as ${r.source}` : r.status === "updated" ? `${r.source} in ${r.project} now has this text` : `Already in ${r.project} as ${r.source}`);
    } catch (e: any) { toast(e.message, "error"); }
  };
  return <select value="" onChange={(e) => e.target.value && use(e.target.value)} aria-label="Use as a source in a project">
    <option value="">Use as a source in…</option>{ps.map((p: any) => <option key={p.id} value={p.id}>{p.key} · {p.name}</option>)}</select>;
}

function History({ refText }: { refText: string }) {
  const h = useAsync(() => api.get<any>(`/api/law/history?ref=${enc(refText)}`), [refText]);
  const [open, setOpen] = useState(0);
  if (h.error) return <ErrorBox error={h.error} onRetry={h.reload} />;
  if (!h.data) return <Loading label="Reading earlier versions from the official source" />;
  const ws = h.data.wordings;
  return (
    <div className="law-history">
      <ol>{ws.map((w: any, i: number) => (
        <li key={i}><button className={`q-item ${open === i ? "on" : ""}`} onClick={() => setOpen(i)}>
          <b>{day(w.from)}</b> {w.to ? `to ${day(w.to)}` : w.from > new Date().toISOString().slice(0, 10) ? "(not in force yet)" : "until now"}
          <span className="muted small">{w.published_in.replace(".", " ").replace("-", ", ")}{w.status === "vervallen" ? " · repealed" : ""}</span></button></li>))}
      </ol>
      <div>
        {ws[open + 1] ? <Diff refText={refText} a={ws[open + 1]} b={ws[open]} /> : <><p className="muted small">{h.data.complete ? "The oldest wording in the official file." : h.data.note}
          {ws[open]?.from <= h.data.source_starts && ` The file starts on ${day(h.data.source_starts)}.`}</p><p className="law-serif law-pre">{ws[open]?.text}</p></>}
      </div>
    </div>
  );
}

function Diff({ refText, a, b }: { refText: string; a: any; b: any }) {
  // both dates lie inside the wordings being compared
  const d = useAsync(() => api.get<any>(`/api/law/diff?ref=${enc(refText)}&a=${a.to}&b=${b.from}`), [refText, a.to, b.from]);
  if (d.error) return <ErrorBox error={d.error} />;
  if (!d.data) return <Loading label="Comparing" />;
  return <><p className="muted small">What changed on {day(b.from)}: <del>removed</del> <ins>added</ins></p>
    <p className="law-serif law-pre">{d.data.segments.map(([k, t]: [string, string], i: number) => k === "old" ? <del key={i}>{t}</del> : k === "new" ? <ins key={i}>{t}</ins> : t)}</p></>;
}

function Decisions({ refText }: { refText: string }) {
  const r = useAsync(() => api.get<any>(`/api/law/decisions?ref=${enc(refText)}`), [refText]);
  if (r.error) return <ErrorBox error={r.error} onRetry={r.reload} />;
  if (!r.data) return <Loading />;
  if (!r.data.total) return <p className="muted">No loaded decision cites this article. Load more with <code>scripts/explorer law cases</code>.</p>;
  return <div className="col gap">{r.data.decisions.map((d: any) => (
    <a key={d.ecli} className="card law-hit" href={go({ ecli: d.ecli })}><b>{d.court}</b><span className="muted small">{day(d.decided)} · {d.ecli}</span>
      <span className="small">{d.summary}</span><span className="muted small">{d.origin === "text" ? `Found in the text: “${d.quote}”` : "Listed by the court"}</span></a>))}
    <p className="muted small">{r.data.total} loaded decision{r.data.total === 1 ? "" : "s"}. This is not all case law.</p></div>;
}

function Decision({ ecli }: { ecli: string }) {
  const r = useAsync(() => api.get<any>(`/api/law/decision?ecli=${enc(ecli)}`), [ecli]);
  if (r.error) return <ErrorBox error={r.error} onRetry={r.reload} />;
  if (!r.data) return <Loading />;
  const d = r.data;
  return (
    <article className="law-article law-decision">
      <h2 className="law-title">{d.court}, {day(d.decided)}</h2>
      <div className="row gap wrap small law-facts"><Id>{d.ecli}</Id><span>{d.case_number}</span><span className="muted">{d.areas.join(", ")}</span><a href={d.url} target="_blank" rel="noreferrer">Official page ↗</a></div>
      {d.summary && <p><b>{d.summary}</b></p>}
      {d.cites.length > 0 && <div className="small law-links"><b>Cites</b> {d.cites.map((c: any) => <a key={c.law + c.number} title={c.quote} href={go({ ref: c.number ? `${c.law}/${c.number}` : "", law: c.law, on: d.decided })}>{c.abbreviations?.[0] || c.name || c.law} {c.number}</a>)}<span className="muted"> opened as the law stood on the day of the decision</span></div>}
      <div className="law-serif law-pre">{d.body}</div>
    </article>
  );
}
