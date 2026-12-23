// CORTEX Composer — a web client for the private CORTEX API (docs/API.md).
// Everything typed is kept in IndexedDB first and saved to CORTEX shortly after; saves carry the
// record version, so a change made elsewhere is never overwritten silently.
"use strict";

// ---------- helpers ----------
const $ = (s, el = document) => el.querySelector(s);
function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith("on") && typeof v === "function") el.addEventListener(k.slice(2), v);
    else if (k === "class") el.className = v;
    else if (k === "value") el.value = v;
    else if (k === "text") el.textContent = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) el.append(kid.nodeType ? kid : String(kid));
  return el;
}
const debounce = (fn, ms) => { let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); }; };
const uid = () => (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random()).toLowerCase();

/** Server-rendered HTML is escaped by CORTEX; this strips anything active as a second line of defence. */
function sanitize(html) {
  const doc = new DOMParser().parseFromString(`<div>${html}</div>`, "text/html");
  doc.querySelectorAll("script,style,iframe,object,embed,link,meta,form,input,button").forEach((n) => n.remove());
  doc.querySelectorAll("*").forEach((n) => {
    for (const a of [...n.attributes]) {
      const v = a.value.trim().toLowerCase();
      if (a.name.startsWith("on") || ((a.name === "href" || a.name === "src") && (v.startsWith("javascript:") || v.startsWith("data:text")))) n.removeAttribute(a.name);
    }
  });
  return doc.body.firstChild;
}

// ---------- API ----------
const API = {
  token: localStorage.getItem("cortex.token"),
  async call(method, path, body) {
    const headers = {};
    if (body !== undefined) headers["Content-Type"] = "application/json";
    if (this.token) headers.Authorization = "Bearer " + this.token;
    let res;
    try {
      res = await fetch("/api/v1/" + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body), cache: "no-store" });
    } catch (e) {
      const err = new Error("No connection to CORTEX"); err.offline = true; throw err;
    }
    let data = null;
    try { data = await res.json(); } catch (_) {}
    if (!res.ok) {
      const err = new Error((data && data.error) || res.statusText); err.status = res.status; err.data = data;
      if (res.status === 401 && path !== "pair") { this.token = null; localStorage.removeItem("cortex.token"); showPairing(); }
      throw err;
    }
    return data;
  },
  get(p) { return this.call("GET", p); },
  post(p, b) { return this.call("POST", p, b || {}); },
  put(p, b) { return this.call("PUT", p, b); },
};

// ---------- offline drafts ----------
const Drafts = {
  db: null,
  open() {
    return new Promise((ok, err) => {
      const r = indexedDB.open("cortex-composer", 1);
      r.onupgradeneeded = () => r.result.createObjectStore("drafts", { keyPath: "localId" });
      r.onsuccess = () => { this.db = r.result; ok(); };
      r.onerror = () => err(r.error);
    });
  },
  tx(mode, fn) {
    return new Promise((ok, err) => {
      if (!this.db) return ok(null);
      const t = this.db.transaction("drafts", mode);
      const req = fn(t.objectStore("drafts"));
      t.oncomplete = () => ok(req && req.result);
      t.onerror = () => err(t.error);
    });
  },
  put(d) { const copy = JSON.parse(JSON.stringify({ ...d, conflict: null })); return this.tx("readwrite", (s) => s.put(copy)); },
  remove(id) { return this.tx("readwrite", (s) => s.delete(id)); },
  all() { return this.tx("readonly", (s) => s.getAll()).then((a) => (a || []).sort((x, y) => y.updatedAt - x.updatedAt)); },
};
const unsynced = (d) => !isEmpty(d) && (!d.syncedAt || d.syncedAt < d.updatedAt);
const isEmpty = (d) => !(d.title || "").trim() && !(d.body || "").trim();

// ---------- state ----------
const MODES = [
  { id: "quick", label: "Capture", kind: "idea" },
  { id: "source", label: "Source", kind: "source" },
  { id: "dialogue", label: "Dialogue", kind: "note" },
  { id: "concept", label: "Concept", kind: "concept" },
  { id: "longform", label: "Long-form", kind: "manuscript" },
];
let vocab = JSON.parse(localStorage.getItem("cortex.vocab") || "null");
let doc = null;          // the draft being edited
let detail = null;       // the server's view of its record: {record, connections, proposals}
let tab = "related";
let preview = false;
let lastField = null;    // last focused text area, for citation insertion
let syncing = false, again = false;
let askDraft = "";       // the question being typed in a dialogue (kept across re-renders)
let agentDraft = "";     // the request being typed in the Links & agents tab

function newDoc(mode, extra = {}) {
  const m = MODES.find((x) => x.id === mode) || MODES[0];
  return { localId: uid(), recordID: null, version: null, mode: m.id, kind: m.kind, quick: m.id === "quick",
           title: "", body: "", fields: {}, tags: [], filed: [], updatedAt: Date.now(), syncedAt: null, ...extra };
}
function modeOf(r) {
  if (r.kind === "source") return "source";
  if (["concept", "theory", "framework"].includes(r.kind)) return "concept";
  if (r.kind === "manuscript") return "longform";
  if (r.fields && r.fields.composer === "dialogue") return "dialogue";
  return "quick";
}
function docFromRecord(r, connections = []) {
  return newDoc(modeOf(r), {
    recordID: r.id, version: r.version, kind: r.kind, quick: false, title: r.title, body: r.body, fields: { ...r.fields },
    tags: r.tags, syncedAt: Date.now(), updatedAt: Date.now(),
    filed: connections.filter((c) => c.outgoing && ["convergencePoint", "dossier", "investmentThesis", "manuscript", "newsletterEdition", "question", "researchHypothesis"].includes(c.other.kind))
      .map((c) => ({ id: c.other.id, title: c.other.title, kind: c.other.kindTitle, relation: c.relation })),
  });
}

// ---------- saving ----------
function setState(kind, text) {
  const el = $("#state");
  el.className = "state " + kind;
  el.title = "";
  el.textContent = text || { empty: "Nothing to save yet", unsaved: "Saving…", saved: "Saved", offline: "Offline draft", conflict: "Changed elsewhere" }[kind] || kind;
}
const persist = debounce(() => Drafts.put(doc), 250);
const scheduleSync = debounce(() => sync(), 1200);

function touch() {
  doc.updatedAt = Date.now();
  if (!doc.conflict) setState(isEmpty(doc) ? "empty" : "unsaved");
  persist();
  scheduleSync();
  updateWords();
}

function payload(d) {
  const filed = d.filed.map((f) => ({ id: f.id, relation: f.relation }));
  if (d.quick) return { quick: true, body: d.body, tags: d.tags, filed };
  return { kind: d.kind, title: d.title, body: d.body, fields: d.fields, tags: d.tags, filed, mode: d.mode };
}

/** Saves a draft to CORTEX. Returns true when CORTEX has exactly this text. */
async function sync(d = doc, reason) {
  if (d === doc && syncing) { again = true; return false; }
  if (isEmpty(d) || d.conflict) return false;
  if (!API.token) { if (d === doc) setState("offline", "Offline draft (not paired)"); return false; }
  const started = d.updatedAt;
  if (d === doc) syncing = true;
  try {
    const body = payload(d);
    const res = d.recordID ? await API.put("records/" + d.recordID, { ...body, version: d.version, reason })
                           : await API.post("records", body);
    d.recordID = res.record.id;
    if (d === doc) localStorage.setItem("cortex.last", d.recordID);
    d.version = res.record.version;
    d.kind = res.record.kind;
    if (d.updatedAt === started) d.syncedAt = Date.now();
    await Drafts.put(d);
    if (d === doc) {
      detail = res;
      setState(unsynced(d) ? "unsaved" : "saved", unsynced(d) ? undefined : "Saved " + new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }));
      renderFiled(); renderModes(); refreshPanel();
      if (d.mode === "longform") refreshStatusSoon();
    }
    return true;
  } catch (e) {
    if (e.status === 409) {
      d.conflict = e.data.current;
      if (d === doc) { setState("conflict"); showConflict(); }
    } else if (d === doc) {
      setState(e.offline ? "offline" : "error", e.offline ? "Offline draft" : "Not saved: " + e.message);
      $("#state").title = e.message;
    }
    return false;
  } finally {
    if (d === doc) {
      syncing = false;
      if (again || (unsynced(d) && d.updatedAt !== started && !d.conflict)) { again = false; scheduleSync(); }
    }
  }
}

async function flushOthers() {
  for (const d of await Drafts.all()) {
    if (d.localId === doc.localId || !unsynced(d)) continue;
    await sync(d);
  }
}

function showConflict() {
  const b = $("#banner");
  b.className = "banner warn";
  b.replaceChildren(
    h("span", {}, "This record was changed elsewhere (in CORTEX, the CLI or by an accepted proposal) while you were writing."),
    h("button", { onclick: useTheirs }, "Use theirs"),
    h("button", { class: "primary", onclick: keepMine }, "Keep mine"),
    h("span", { class: "muted" }, "Either way, the other version stays in the record's history."));
  b.hidden = false;
}
function useTheirs() {
  const cur = doc.conflict;
  Object.assign(doc, { conflict: null, version: cur.version, title: cur.title, body: cur.body, fields: { ...cur.fields }, tags: cur.tags,
                       quick: false, syncedAt: Date.now(), updatedAt: Date.now() });
  $("#banner").hidden = true;
  Drafts.put(doc); renderEditor(); setState("saved");
}
function keepMine() {
  doc.version = doc.conflict.version;
  doc.conflict = null;
  $("#banner").hidden = true;
  sync(doc, "conflict");
}

/** Picks up changes made elsewhere while nothing is pending here. */
async function poll() {
  if (!doc || !doc.recordID || !API.token || doc.conflict || document.hidden) return;
  try {
    const d = await API.get("records/" + doc.recordID);
    const sig = (x) => x ? x.proposals.map((p) => p.id).join() + "|" + x.connections.map((c) => c.linkID).join() : "";
    const changed = sig(d) !== sig(detail);
    const statusChanged = !detail || !detail.record || detail.record.status !== d.record.status;
    detail = d;
    if (statusChanged && doc.mode === "longform") refreshStatusSoon();
    if (changed && doc.mode === "dialogue") renderEditor();
    if (changed) refreshPanel(true);
    if (d.record.version !== doc.version && !unsynced(doc) && !syncing) {
      Object.assign(doc, { version: d.record.version, title: d.record.title, body: d.record.body, fields: { ...d.record.fields }, tags: d.record.tags, quick: false, syncedAt: Date.now() });
      Drafts.put(doc); renderEditor();
    }
  } catch (_) {}
}

// ---------- rendering ----------
function renderModes() {
  const nav = $("#modes");
  nav.replaceChildren(...MODES.map((m) => h("button", {
    class: m.id === doc.mode ? "on" : "", role: "tab", "aria-selected": String(m.id === doc.mode),
    disabled: !!doc.recordID && m.id !== doc.mode, title: doc.recordID ? "The mode is fixed once saved" : m.label,
    onclick: () => switchMode(m.id),
  }, m.label)));
}
function switchMode(mode) {
  if (doc.recordID || mode === doc.mode) return;
  const m = MODES.find((x) => x.id === mode);
  doc.mode = m.id; doc.kind = m.kind; doc.quick = m.id === "quick";
  if (!doc.quick && !doc.title && doc.body) { doc.title = doc.body.split("\n")[0].slice(0, 120); }
  touch(); renderModes(); renderEditor(); refreshPanel();
}

function fieldInputs(kind, skip = []) {
  const k = vocab && vocab.kinds.find((x) => x.id === kind);
  if (!k) return [];
  return k.fields.filter((f) => !skip.includes(f.key)).map((f) => {
    const val = doc.fields[f.key] || "";
    if (kind === "manuscript" && f.key === "slug") return slugInput(f, val);
    const set = (e) => { const v = e.target.value; if (v) doc.fields[f.key] = v; else delete doc.fields[f.key]; touch(); };
    let input;
    if (f.type === "choice") input = h("select", { onchange: set }, h("option", { value: "" }, "–"), ...f.options.map((o) => h("option", { value: o, selected: o === val }, o)));
    else if (f.type === "longText") input = h("textarea", { rows: 3, oninput: set, onfocus: (e) => (lastField = e.target) }, val);
    else input = h("input", { type: f.type === "url" ? "url" : "text", value: val, oninput: set });
    return h("label", { class: f.type === "longText" ? "wide" : "" }, f.label, input);
  });
}

function bodyArea(cls, placeholder) {
  const t = h("textarea", { class: cls, placeholder, spellcheck: "true",
    oninput: (e) => { doc.body = e.target.value; touch(); }, onfocus: (e) => (lastField = e.target) });
  t.value = doc.body;
  return t;
}
/** The slug field: checked as you type against the rule CORTEX's approval uses (from /vocabulary). */
function slugInput(f, val) {
  const rule = vocab && vocab.slugPattern ? new RegExp(vocab.slugPattern) : null;
  const hint = h("span", { class: "hint slug-hint" });
  const check = (v) => {
    hint.className = "hint slug-hint";
    if (!rule) { hint.textContent = ""; return; }
    if (!v) { hint.textContent = "Needed before approval."; return; }
    const ok = rule.test(v);
    hint.classList.add(ok ? "ok" : "bad");
    hint.textContent = ok ? "Valid slug" : "Only lowercase letters, digits and single hyphens (e.g. make-buy-or-prompt).";
  };
  const input = h("input", { type: "text", value: val, spellcheck: "false", autocapitalize: "off", "aria-label": f.label,
    oninput: (e) => { const v = e.target.value; if (v) doc.fields.slug = v; else delete doc.fields.slug; check(v); touch(); } });
  const suggest = h("button", { type: "button", title: "Make a slug from the title, as CORTEX would", onclick: async (e) => {
    e.preventDefault();
    if (!doc.title.trim()) { note("Give the manuscript a title first.", true); return; }
    try {
      const r = await API.get("slug-suggestion?title=" + encodeURIComponent(doc.title));
      input.value = r.slug;
      input.dispatchEvent(new Event("input"));
    } catch (err) { note(err.offline ? "Suggesting a slug needs CORTEX (offline)." : err.message, true); }
  } }, "Suggest");
  check(val);
  return h("div", { class: "field" }, h("span", {}, f.label), h("span", { class: "slug-row" }, input, suggest), hint);
}

// ---------- editorial status (long-form) ----------
const STATUS_TEXT = {
  Draft: "In CORTEX ▸ Publications as a Draft.",
  Review: "In Review. Approve it in CORTEX ▸ Publications.",
  Approved: "Approved in CORTEX. Publishing happens there.",
  Published: "Published.",
  Revised: "Changed since it was published. Approve again in CORTEX ▸ Publications.",
};
const refreshStatusSoon = debounce(() => refreshStatus(), 600);

/** Shows where this manuscript stands on the editorial desk, from GET publication/:id (read-only). */
async function refreshStatus() {
  const box = $("#lf-status");
  if (!box || !doc || doc.mode !== "longform") return;
  if (!doc.recordID) {
    box.replaceChildren(h("div", { class: "status-row" }, h("span", { class: "pill" }, "Not saved"),
      h("span", { class: "hint" }, "Once saved, it appears in CORTEX ▸ Publications as a Draft.")));
    return;
  }
  const id = doc.recordID;
  let s;
  try { s = await API.get("publication/" + id); }
  catch (e) { box.replaceChildren(h("span", { class: "hint" }, e.offline ? "Status needs CORTEX (offline)." : "Status unavailable: " + e.message)); return; }
  const now = $("#lf-status");
  if (!now || !doc || doc.recordID !== id) return;
  const blocking = s.issues.filter((i) => i.severity === "blocking");
  const warnings = s.issues.filter((i) => i.severity !== "blocking");
  let text = STATUS_TEXT[s.status] || "";
  if (s.status === "Approved" && s.awaitingConfirmation) text = "Delivered; waiting for Convergency to confirm it.";
  if (s.status === "Published" && s.revisionNumber) text = `Published revision ${s.revisionNumber}.`;
  const row = h("div", { class: "status-row" }, h("span", { class: "pill st-" + s.status.toLowerCase() }, s.status), h("span", { class: "hint" }, text));
  if (s.publicURL && /^https?:\/\//.test(s.publicURL)) row.append(h("a", { href: s.publicURL, target: "_blank", rel: "noopener" }, "Public page"));
  if (s.status === "Draft") {
    row.append(h("span", { class: "spacer" }), h("button", { onclick: sendToReview, title: blocking.length
      ? "You can send it now; CORTEX will not approve it until the problems below are fixed."
      : "Move it to Review in CORTEX. Approval and publishing stay in the app." }, "Send to Review"));
  }
  const kids = [row];
  if (["Draft", "Review", "Revised"].includes(s.status) && s.issues.length) {
    kids.push(h("ul", { class: "issues" },
      ...blocking.map((i) => h("li", { class: "bad" }, i.message)),
      ...warnings.map((i) => h("li", { class: "warn" }, i.message))));
  } else if (["Draft", "Review", "Revised"].includes(s.status)) {
    kids.push(h("p", { class: "hint ok" }, "Ready for approval."));
  }
  now.replaceChildren(...kids);
}

/** Draft → Review (the same manual step as the app's button). Saves first; version-checked. */
async function sendToReview() {
  if (unsynced(doc) && !(await sync())) { note("Save the manuscript first (it is not in CORTEX yet).", true); return; }
  try {
    const res = await API.post(`records/${doc.recordID}/submit-for-review`, { version: doc.version });
    doc.version = res.record.version;
    detail = res;
    await Drafts.put(doc);
    note("Sent to Review. Approve it in CORTEX ▸ Publications.");
  } catch (e) {
    if (e.status === 409 && e.data && e.data.current) { doc.conflict = e.data.current; setState("conflict"); showConflict(); }
    else note(e.offline ? "Sending to Review needs CORTEX (offline)." : e.message, true);
  }
  refreshStatus();
}

function titleInput(placeholder) {
  return h("input", { class: "title-input", placeholder, value: doc.title, oninput: (e) => { doc.title = e.target.value; touch(); } });
}

function renderEditor() {
  const ed = $("#editor");
  ed.replaceChildren();
  if (doc.mode === "quick") {
    if (doc.quick) {
      ed.append(h("div", { class: "sheet" },
        bodyArea("capture", "Capture a thought, a quotation, a link…"),
        h("div", { class: "hint" }, "The first line becomes the title. Start with a kind to file it (theory: …, quote: …, cp: …), add #tags and !1–!3 for priority.")));
    } else {
      ed.append(h("div", { class: "sheet" }, h("div", { class: "muted" }, detail ? detail.record.kindTitle : ""), titleInput("Title"),
        h("div", { class: "grid" }, ...fieldInputs(doc.kind)), bodyArea("prose", "Notes")));
    }
  } else if (doc.mode === "source") {
    ed.append(h("div", { class: "sheet" },
      titleInput("Source title"),
      h("div", { class: "grid" }, ...fieldInputs("source")),
      h("label", { class: "stack" }, "Notes and quotations (with page references)", bodyArea("prose", "")),
      h("div", { class: "hint" }, "A captured source stays unverified until you check its details against the original in CORTEX. Citation keys are never invented: add the one you use.")));
  } else if (doc.mode === "concept") {
    ed.append(h("div", { class: "sheet" },
      titleInput("Concept"),
      h("div", { class: "grid" }, ...fieldInputs(doc.kind)),
      h("label", { class: "stack" }, "Development", bodyArea("prose", "How you understand it, where it applies, open questions"))));
  } else if (doc.mode === "dialogue") {
    renderDialogue(ed);
  } else {
    renderLongform(ed);
  }
  updateWords();
}

function turns(body) {
  const out = [];
  for (const block of body.split(/\n\n(?=\*\*[^*\n]+:\*\*)/)) {
    const m = block.match(/^\*\*([^*\n]+):\*\*\s*([\s\S]*)$/);
    if (m) out.push({ who: m[1], text: m[2].trim() });
    else if (block.trim()) out.push({ who: "Note", text: block.trim() });
  }
  return out;
}

function renderDialogue(ed) {
  const list = h("div", { class: "dialogue" });
  const ts = turns(doc.body);
  if (!ts.length) list.append(h("p", { class: "muted" }, "Think out loud with a research agent. Each question becomes part of this record. Answers arrive as proposals that you accept or reject; nothing an agent writes is saved without you."));
  for (const t of ts) list.append(h("div", { class: "turn" + (t.who === "You" ? "" : " agent") }, h("div", { class: "who" }, t.who), h("div", { class: "text" }, t.text)));
  const pending = (detail && detail.proposals) || [];
  for (const p of pending) list.append(proposalCard(p, true));
  const q = h("textarea", { placeholder: "Ask a question… (⌘↩)", rows: 2, oninput: (e) => (askDraft = e.target.value),
    onkeydown: (e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) { e.preventDefault(); ask(q); } } });
  q.value = askDraft;
  list.append(h("div", { class: "ask" }, q, h("button", { class: "primary", onclick: () => ask(q) }, "Ask")));
  ed.append(list);
  ed.scrollTop = ed.scrollHeight;
}

async function ask(input) {
  const question = input.value.trim();
  if (!question) return;
  input.disabled = true;
  try {
    if (!doc.recordID) {
      if (!doc.title) doc.title = question.slice(0, 100);
      doc.updatedAt = Date.now();
      if (!(await sync())) throw new Error("Save the dialogue first (are you offline?)");
    }
    const res = await API.post(`records/${doc.recordID}/ask`, { question, version: doc.version });
    detail = res.record;
    Object.assign(doc, { body: res.record.record.body, version: res.record.record.version, syncedAt: Date.now(), updatedAt: Date.now() });
    await Drafts.put(doc);
    input.value = ""; askDraft = "";
    note(res.request.started ? "Asked. An agent is working on it; its answer will appear here as a proposal."
                             : "Asked. No agent command is set in CORTEX, so the request waits for an agent that reads `cortex requests`.");
    renderEditor();
  } catch (e) {
    note(e.status === 409 ? "The dialogue changed elsewhere; it has been reloaded. Ask again." : e.message, true);
    if (e.status === 409) { doc.conflict = e.data.current; useTheirs(); }
  } finally { input.disabled = false; }
}

function note(text, warn) {
  const b = $("#banner");
  b.className = "banner" + (warn ? " warn" : "");
  b.replaceChildren(h("span", {}, text), h("button", { class: "quiet", onclick: () => (b.hidden = true) }, "Dismiss"));
  b.hidden = false;
}

function renderLongform(ed) {
  const wrap = h("div", { class: "longform" + (preview ? " split" : "") });
  const details = h("details", {}, h("summary", { class: "muted" }, "Article details"), h("div", { class: "grid" }, ...fieldInputs("manuscript")));
  const area = bodyArea("manuscript", "Write. Cite with [@citekey] — find keys in the Cite tab.");
  area.addEventListener("input", debounce(() => preview && renderPreview(), 700));
  const outline = h("select", { onchange: (e) => { const o = +e.target.value; area.focus(); area.setSelectionRange(o, o); e.target.value = ""; } }, h("option", { value: "" }, "Outline…"));
  const tools = h("div", { class: "tools" },
    h("button", { onclick: () => { preview = !preview; renderEditor(); } }, preview ? "Hide preview" : "Preview"),
    h("button", { onclick: checkpoint, disabled: !doc.recordID, title: "Keep a named version in the history" }, "Checkpoint"),
    h("button", { onclick: showHistory, disabled: !doc.recordID }, "History"),
    outline,
    h("span", { class: "spacer" }),
    h("span", { class: "muted", id: "lf-words" }));
  const status = h("div", { id: "lf-status", class: "pubstatus", "aria-live": "polite" });
  wrap.append(h("div", { class: "pane" }, h("div", { class: "write" }, titleInput("Title"), status, tools, details, area)));
  if (preview) wrap.append(h("div", { class: "pane preview", id: "preview" }, h("p", { class: "muted" }, "Rendering…")));
  ed.append(wrap);
  if (preview) renderPreview();
  if (doc.recordID || doc.body) fillOutline(outline);
  refreshStatus();
}

async function fillOutline(select) {
  const items = [...doc.body.matchAll(/^(#{1,3})\s+(.+)$/gm)];
  for (const m of items) select.append(h("option", { value: m.index }, "  ".repeat(m[1].length - 1) + m[2]));
}

async function renderPreview() {
  const box = $("#preview");
  if (!box) return;
  try {
    const r = await API.post("render", { recordID: doc.recordID, title: doc.title, body: doc.body, fields: doc.fields });
    const parts = [h("h1", {}, doc.title || "Untitled")];
    if (doc.fields.abstract) parts.push(h("p", { class: "muted" }, doc.fields.abstract));
    parts.push(sanitize(r.html));
    if (r.unresolved.length) parts.push(h("p", { class: "tag-unverified" }, "No source in CORTEX for: " + r.unresolved.map((k) => "@" + k).join(", ")));
    if (r.unverified.length) parts.push(h("p", { class: "tag-unverified" }, "Cited but not yet verified: " + r.unverified.map((s) => s.title).join("; ")));
    if (r.bibliography.length) {
      const ol = h("ol");
      for (const b of r.bibliography) ol.append(h("li", {}, sanitize(b)));
      parts.push(h("div", { class: "refs" }, h("strong", {}, "References"), ol));
    }
    box.replaceChildren(...parts);
  } catch (e) {
    box.replaceChildren(h("p", { class: "muted" }, e.offline ? "Preview needs CORTEX (offline)." : e.message));
  }
}

async function checkpoint() {
  const label = prompt("Name this version (optional)", "");
  if (label === null) return;
  if (unsynced(doc)) await sync();
  try { await API.post(`records/${doc.recordID}/checkpoint`, { label }); note("Version kept in the history."); }
  catch (e) { note(e.message, true); }
}

async function showHistory() {
  let revs;
  try { revs = await API.get(`records/${doc.recordID}/revisions`); } catch (e) { return note(e.message, true); }
  openPicker("History", revs.map((r) => ({
    label: `${new Date(r.createdAt).toLocaleString()} · ${r.label || r.reason}`, kind: "v" + r.version,
    action: async () => {
      const full = await API.get("revisions/" + r.id);
      showDiff(full);
    },
  })), null);
}

function showDiff(rev) {
  const a = rev.body.split("\n"), b = doc.body.split("\n");
  const sa = new Set(a), sb = new Set(b);
  const lines = [...a.filter((l) => !sb.has(l)).map((l) => ["−", l]), ...b.filter((l) => !sa.has(l)).map((l) => ["+", l])];
  const d = $("#picker");
  const list = $("#picker-list");
  $("#picker-q").hidden = true;
  list.replaceChildren(
    h("li", { class: "muted" }, `Version ${rev.version} (${rev.label || rev.reason}) compared with your text: ${lines.filter((l) => l[0] === "−").length} lines only there, ${lines.filter((l) => l[0] === "+").length} only here.`),
    ...lines.slice(0, 200).map(([s, l]) => h("li", { class: s === "+" ? "" : "muted" }, h("code", {}, s + " " + l))),
    h("li", {}, h("button", { class: "primary", onclick: (e) => { e.preventDefault(); doc.body = rev.body; doc.title = rev.title || doc.title; touch(); renderEditor(); d.close(); note("Restored into the editor. It saves as a new version; the current text stays in the history."); } }, "Restore this version into the editor")));
  if (!d.open) d.showModal();
}

function updateWords() {
  const n = (doc.body.match(/\S+/g) || []).length;
  $("#words").textContent = doc.mode === "longform" || doc.mode === "dialogue" ? `${n} words` : "";
  const lf = $("#lf-words");
  if (lf) lf.textContent = `${n} words`;
}

function renderFiled() {
  const box = $("#filed");
  box.replaceChildren(...doc.filed.map((f) => h("span", { class: "chip", title: f.kind || "" },
    `${relationLabel(f.relation)} ${f.title}`,
    doc.recordID ? null : h("button", { "aria-label": "Remove", onclick: () => { doc.filed = doc.filed.filter((x) => x.id !== f.id); touch(); renderFiled(); } }, "×"))));
}
const relationLabel = (r) => ((vocab && vocab.relations.find((x) => x.id === r)) || { forward: r }).forward;

// ---------- context panel ----------
function setTab(t) {
  tab = t;
  document.querySelectorAll(".tabs button").forEach((b) => b.classList.toggle("on", b.dataset.tab === t));
  refreshPanel();
}

function recordCard(r, actions = []) {
  return h("div", { class: "card" },
    h("div", { class: "meta" }, h("span", {}, r.sourceType || r.kindTitle), !r.verified ? h("span", { class: "tag-unverified" }, "unverified") : null,
      r.aiGenerated ? h("span", { class: "tag-ai" }, "AI-suggested") : null, r.citekey ? h("code", {}, "@" + r.citekey) : null),
    h("div", { class: "t" }, r.title),
    r.excerpt ? h("div", { class: "x" }, r.excerpt) : null,
    h("div", { class: "acts" }, ...actions));
}

function connectAction(r) {
  const already = doc.filed.some((f) => f.id === r.id);
  return h("button", { class: "link", disabled: already || r.id === doc.recordID, onclick: () => {
    doc.filed.push({ id: r.id, title: r.title, kind: r.kindTitle, relation: r.kind === "source" ? "cites" : "related" });
    touch(); renderFiled(); refreshPanel();
  } }, already ? "Connected" : "Connect");
}
const openAction = (r) => h("button", { class: "link", onclick: () => openRecord(r.id) }, "Open");

function proposalCard(p, inline) {
  const added = p.proposedBody && p.proposedBody.startsWith(doc.body) ? p.proposedBody.slice(doc.body.length).trim() : p.proposedBody;
  return h("div", { class: "card proposal" },
    h("div", { class: "who" }, `${p.actionTitle} proposed by ${p.agent}`),
    h("div", { class: inline ? "text" : "t" }, added || p.summary),
    p.rationale ? h("div", { class: "x" }, p.rationale) : null,
    h("div", { class: "acts" },
      h("button", { onclick: () => decide(p, "reject") }, "Reject"),
      h("button", { class: "primary", onclick: () => decide(p, "accept") }, "Accept")));
}

async function decide(p, what) {
  try {
    if (what === "accept" && unsynced(doc)) await sync();
    await API.post(`proposals/${p.id}/${what}`);
    if (doc.recordID) {
      detail = await API.get("records/" + doc.recordID);
      if (detail.record.version !== doc.version) {
        Object.assign(doc, { version: detail.record.version, title: detail.record.title, body: detail.record.body, fields: { ...detail.record.fields }, tags: detail.record.tags, syncedAt: Date.now(), updatedAt: Date.now() });
        await Drafts.put(doc);
      }
    }
    renderEditor(); refreshPanel();
  } catch (e) { note(e.message, true); }
}

// ---------- the cited article beside a long-form draft ----------
const citedSources = () => (doc.mode === "longform" && detail ? detail.connections : [])
  .filter((c) => c.outgoing && c.relation === "cites" && c.other.kind === "source" && c.other.excerpt);
/** The Article tab exists while the draft cites a source that has text. */
function updateArticleTab() {
  const any = citedSources().length > 0;
  $("#article-tab").hidden = !any;
  if (!any && tab === "article") setTab("related");
}
async function articleView() {
  const out = [h("div", { class: "hint" }, "Click a passage to quote it in your text, with its citation.")];
  for (const c of citedSources()) {
    const s = (await API.get("records/" + c.other.id)).record, key = s.fields.citekey;
    const url = /^https?:\/\//i.test(s.fields.url || "") ? s.fields.url : null;
    out.push(h("div", { class: "article-text" }, h("h3", {}, s.title),
      h("div", { class: "hint" }, [s.fields.container, s.fields.authors].filter(Boolean).join(" · "), " ", url ? h("a", { href: url, target: "_blank", rel: "noopener noreferrer" }, "Original") : null),
      c.other.verified ? h("div", { class: "hint ok" }, "Checked against the original") : h("div", { class: "check" },
        h("span", { class: "hint" }, "Compare the title, author and date with the original. A piece can only be approved once its sources are checked."),
        h("button", { onclick: () => markChecked(s) }, "I checked this source")),
      ...s.body.split(/\n\s*\n/).filter((p) => p.trim()).map((p) => /^#+ /.test(p) ? h("h4", {}, p.replace(/^#+ /, ""))
        : h("button", { class: "para", onclick: () => insertQuote(p.replace(/^(> ?|- )/gm, "").replace(/\s+/g, " ").trim(), key) }, p.replace(/^(> ?|- )/gm, "")))));
  }
  return out;
}
async function markChecked(s) {
  try {
    await API.post(`records/${s.id}/verify`, { version: s.version });
    detail = await API.get("records/" + doc.recordID);
    refreshPanel(); refreshStatus();
  } catch (e) { note(e.status === 409 ? "The source changed since you opened it. Look at it again." : e.message, true); if (e.status === 409) refreshPanel(); }
}
/** Puts a quoted, cited passage on its own lines at the cursor. */
function insertQuote(text, key) {
  const t = $("#editor textarea.manuscript");
  if (!t) return;
  const at = t.selectionEnd ?? t.value.length, before = t.value.slice(0, at), after = t.value.slice(at);
  const lead = !before || before.endsWith("\n\n") ? "" : before.endsWith("\n") ? "\n" : "\n\n";
  t.setRangeText(`${lead}> ${text}${key ? ` [@${key}]` : ""}${after.startsWith("\n\n") ? "" : "\n\n"}`, at, at, "end");
  t.dispatchEvent(new Event("input"));
  t.focus();
}

let panelToken = 0;
async function refreshPanel(quiet) {
  updateArticleTab();
  if (quiet && tab !== "links") return;
  const my = ++panelToken;
  const body = $("#tab-body");
  const put = (...kids) => { if (my === panelToken) body.replaceChildren(...kids); };
  try {
    if (tab === "article") put(...(await articleView()));
    else if (tab === "related") put(...(await relatedView()));
    else if (tab === "cite") put(...citeView());
    else if (tab === "links") put(...linksView());
    else put(...(await canvasView()));
  } catch (e) {
    put(h("p", { class: "muted" }, e.offline ? "Context needs a connection to CORTEX. Your writing is kept as an offline draft." : e.message));
  }
}

async function relatedView() {
  const out = [];
  const seen = new Set([doc.recordID, ...doc.filed.map((f) => f.id)]);
  const near = [];
  for (const f of doc.filed) {
    const d = await API.get("records/" + f.id);
    for (const c of d.connections) if (!seen.has(c.other.id)) { seen.add(c.other.id); near.push(c.other); }
  }
  const text = (doc.title + " " + doc.body.slice(-800)).toLowerCase();
  const words = [...new Set(text.split(/[^\p{L}]+/u).filter((w) => w.length > 5))].slice(0, 5);
  for (const w of words) for (const r of await API.get("search?limit=4&q=" + encodeURIComponent(w))) if (!seen.has(r.id)) { seen.add(r.id); near.push(r); }
  out.push(h("div", { class: "section-title" }, "Related in CORTEX"));
  if (!near.length) out.push(h("p", { class: "muted" }, "Write a little, or file this under a convergence point or dossier."));
  for (const r of near.slice(0, 20)) out.push(recordCard(r, [openAction(r), connectAction(r)]));
  return out;
}

function citeView() {
  const results = h("div", { class: "stack" });
  const search = async (q) => {
    const list = await API.get("citations?q=" + encodeURIComponent(q));
    results.replaceChildren(...(list.length ? list : []).map((c) => recordCard(c.source, [
      c.citekey ? h("button", { class: "link", onclick: () => insertCitation(c.citekey) }, "Cite") : h("span", { class: "faint" }, "no citation key"),
      connectAction(c.source),
    ])));
    if (!list.length) results.append(h("p", { class: "muted" }, "No sources found. Add one in Source mode or in CORTEX."));
  };
  const input = h("input", { type: "search", placeholder: "Find a source to cite", oninput: debounce((e) => search(e.target.value).catch(() => {}), 250) });
  search("").catch((e) => results.replaceChildren(h("p", { class: "muted" }, e.message)));
  return [input, h("div", { class: "hint" }, "Only sources stored in CORTEX can be cited. Unverified ones are marked."), results];
}

function insertCitation(key) {
  const t = lastField && document.body.contains(lastField) ? lastField : $("#editor textarea");
  if (!t) return;
  const s = t.selectionStart ?? t.value.length, e = t.selectionEnd ?? s;
  const text = `[@${key}]`;
  t.setRangeText(text, s, e, "end");
  t.dispatchEvent(new Event("input"));
  t.focus();
}

function linksView() {
  const out = [];
  const instr = h("textarea", { rows: 3, oninput: (e) => (agentDraft = e.target.value), placeholder: doc.recordID ? "Ask an agent about this record: find evidence, counterarguments, related theories…" : "Save something first, then ask an agent about it." });
  instr.value = agentDraft;
  const status = h("div", { class: "hint" });
  out.push(h("div", { class: "section-title" }, "Ask an agent"), instr,
    h("div", { class: "acts" }, h("button", { disabled: !doc.recordID, onclick: async () => {
      try {
        const r = await API.post("agent-requests", { instruction: instr.value, recordIDs: [doc.recordID], mode: doc.mode });
        instr.value = ""; agentDraft = "";
        status.textContent = r.started ? "Sent. Proposals will appear below for you to accept or reject." : "Saved as a request. No agent command is set in CORTEX; an agent can pick it up with `cortex requests`.";
      } catch (e) { status.textContent = e.message; }
    } }, "Ask")), status);
  const props = (detail && detail.proposals) || [];
  if (props.length) out.push(h("div", { class: "section-title" }, "Waiting for your decision"), ...props.map((p) => proposalCard(p)));
  const conns = (detail && detail.connections) || [];
  out.push(h("div", { class: "section-title" }, "Connections"));
  if (!conns.length) out.push(h("p", { class: "muted" }, "None yet."));
  for (const c of conns) out.push(recordCard(c.other, [h("span", { class: "faint" }, c.label + (c.strength ? ` (${c.strength})` : "")), openAction(c.other)]));
  return out;
}

// ---------- canvas ----------
async function canvasView() {
  const center = doc.recordID || (doc.filed[0] && doc.filed[0].id);
  if (!center) return [h("p", { class: "muted" }, "Save or file this record to explore its neighbourhood.")];
  return [h("div", { class: "hint" }, "Drag to arrange, click a node to centre on it, double-click to open it here."), await canvas(center)];
}

async function canvas(centerID) {
  const g = await API.get(`graph/${centerID}?depth=2`);
  const W = 300, H = 420;
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("class", "canvas");
  svg.setAttribute("viewBox", `0 0 ${W} ${H}`);
  const S = (tag, attrs) => { const e = document.createElementNS("http://www.w3.org/2000/svg", tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); return e; };
  const golden = Math.PI * (3 - Math.sqrt(5));
  const nodes = g.nodes.map((n, i) => ({ ...n, x: W / 2 + Math.cos(i * golden) * (50 + n.depth * 60), y: H / 2 + Math.sin(i * golden) * (50 + n.depth * 60), vx: 0, vy: 0 }));
  const byId = Object.fromEntries(nodes.map((n) => [n.record.id, n]));
  const edges = g.edges.filter((e) => byId[e.from] && byId[e.to]);
  for (let it = 0; it < 220; it++) {
    for (const a of nodes) for (const b of nodes) if (a !== b) {
      const dx = a.x - b.x, dy = a.y - b.y, d2 = Math.max(dx * dx + dy * dy, 40), f = 900 / d2;
      a.vx += dx * f / 10; a.vy += dy * f / 10;
    }
    for (const e of edges) {
      const a = byId[e.from], b = byId[e.to], dx = b.x - a.x, dy = b.y - a.y, d = Math.hypot(dx, dy) || 1, f = (d - 70) * 0.02;
      a.vx += dx / d * f * d / 10; a.vy += dy / d * f * d / 10; b.vx -= dx / d * f * d / 10; b.vy -= dy / d * f * d / 10;
    }
    for (const n of nodes) {
      if (n.record.id === g.root) { n.x = W / 2; n.y = H / 2; continue; }
      n.x = Math.min(W - 20, Math.max(20, n.x + n.vx * 0.5)); n.y = Math.min(H - 14, Math.max(14, n.y + n.vy * 0.5)); n.vx *= 0.5; n.vy *= 0.5;
    }
  }
  const lines = edges.map((e) => { const l = S("line", {}); l.append(S("title", {})); l.firstChild.textContent = e.label; svg.append(l); return [l, e]; });
  const draw = () => { for (const [l, e] of lines) { const a = byId[e.from], b = byId[e.to]; l.setAttribute("x1", a.x); l.setAttribute("y1", a.y); l.setAttribute("x2", b.x); l.setAttribute("y2", b.y); } for (const n of nodes) { const left = n.x > W * 0.55; n.c.setAttribute("cx", n.x); n.c.setAttribute("cy", n.y); n.t.setAttribute("x", left ? n.x - 9 : n.x + 9); n.t.setAttribute("text-anchor", left ? "end" : "start"); n.t.setAttribute("y", n.y + 4); } };
  const css = getComputedStyle(document.documentElement);
  for (const n of nodes) {
    const root = n.record.id === g.root;
    n.c = S("circle", { r: root ? 9 : 6, fill: root ? css.getPropertyValue("--accent") : n.record.aiGenerated ? css.getPropertyValue("--ai") : n.record.kind === "source" ? "#9a7b55" : css.getPropertyValue("--muted") });
    if (!n.record.verified) n.c.setAttribute("stroke-dasharray", "2 2");
    const tt = S("title", {}); tt.textContent = `${n.record.kindTitle}: ${n.record.title}`; n.c.append(tt);
    n.t = S("text", {}); n.t.textContent = n.record.title.length > 22 ? n.record.title.slice(0, 21) + "…" : n.record.title;
    svg.append(n.c, n.t);
    let drag = null, moved = false;
    n.c.addEventListener("pointerdown", (e) => { drag = svg.getScreenCTM().inverse(); moved = false; n.c.setPointerCapture(e.pointerId); });
    n.c.addEventListener("pointermove", (e) => { if (!drag) return; const p = new DOMPoint(e.clientX, e.clientY).matrixTransform(drag); n.x = p.x; n.y = p.y; moved = true; draw(); });
    n.c.addEventListener("pointerup", async () => {
      drag = null;
      if (moved) return;
      if (n.c.dataset.clicked) { openRecord(n.record.id); return; }
      n.c.dataset.clicked = "1";
      setTimeout(async () => { if (!n.c.dataset.clicked) return; delete n.c.dataset.clicked; const box = $("#tab-body"); box.replaceChildren(h("div", { class: "hint" }, "Click: centre · double-click: open · ← "), h("button", { class: "link", onclick: () => refreshPanel() }, "back to this record"), await canvas(n.record.id), recordCard(n.record, [openAction(n.record), connectAction(n.record)])); }, 260);
    });
  }
  draw();
  return svg;
}

// ---------- picker ----------
function openPicker(title, items, search) {
  const d = $("#picker"), q = $("#picker-q"), list = $("#picker-list");
  q.hidden = !search;
  q.value = "";
  q.placeholder = title;
  const fill = (rows) => list.replaceChildren(...rows.map((it) => it.header ? h("li", { class: "section-title" }, it.header)
    : h("li", {}, h("button", { onclick: (e) => { e.preventDefault(); d.close(); it.action(); } }, h("span", {}, it.label), h("span", { class: "k" }, it.kind || "")))));
  fill(items);
  q.oninput = debounce(async () => { if (search) fill(await search(q.value)); }, 200);
  if (!d.open) d.showModal();
  if (search) q.focus();
}

async function openDialog() {
  const drafts = (await Drafts.all()).filter((d) => unsynced(d) && d.localId !== doc.localId);
  const draftItems = drafts.length ? [{ header: "Offline drafts not yet in CORTEX" }, ...drafts.map((d) => ({ label: d.title || (d.body || "").split("\n")[0] || "Untitled", kind: d.mode, action: () => load(d) }))] : [];
  const recent = await API.get("records?limit=30").catch(() => []);
  const toItems = (rs) => rs.map((r) => ({ label: r.title, kind: r.kindTitle, action: () => openRecord(r.id) }));
  openPicker("Open a record", [...draftItems, { header: "Recent" }, ...toItems(recent)],
    async (q) => [...draftItems, ...toItems(q.trim() ? await API.get("search?q=" + encodeURIComponent(q)).catch(() => []) : recent)]);
}

async function fileDialog() {
  const targets = await API.get("filing-targets").catch((e) => { note(e.message, true); return null; });
  if (!targets) return;
  const items = (list) => list.map((r) => ({ label: r.title, kind: r.kindTitle, action: () => {
    if (doc.filed.some((f) => f.id === r.id)) return;
    doc.filed.push({ id: r.id, title: r.title, kind: r.kindTitle, relation: ["theory", "framework", "concept"].includes(doc.kind) ? "appliesTo" : "partOf" });
    touch(); renderFiled(); refreshPanel();
  } }));
  openPicker("Convergence point, dossier, thesis, manuscript…", items(targets),
    async (q) => items(targets.filter((t) => t.title.toLowerCase().includes(q.toLowerCase()))));
}

// ---------- loading ----------
async function load(d) {
  if (doc && unsynced(doc)) await sync();
  doc = d;
  detail = null;
  $("#banner").hidden = true;
  renderModes(); renderEditor(); renderFiled();
  setState(isEmpty(doc) ? "empty" : unsynced(doc) ? "unsaved" : "saved");
  if (doc.recordID) { localStorage.setItem("cortex.last", doc.recordID); try { detail = await API.get("records/" + doc.recordID); } catch (_) {} }
  if (doc.mode === "dialogue") renderEditor();
  refreshPanel();
  if (unsynced(doc)) scheduleSync();
}

async function openRecord(id, fallbackToNew) {
  const local = (await Drafts.all()).find((d) => d.recordID === id && unsynced(d));
  if (local) return load(local);
  try {
    const d = await API.get("records/" + id);
    await load(docFromRecord(d.record, d.connections));
    detail = d;
    if (citedSources().length) setTab("article"); else refreshPanel();
  } catch (e) {
    if (fallbackToNew) { localStorage.removeItem("cortex.last"); return startNew("quick"); }
    note(e.message, true);
  }
}

async function startNew(mode = "quick", ctx = {}) {
  const d = newDoc(mode);
  if (ctx.text) d.body = ctx.text;
  if (ctx.title) { d.title = ctx.title; if (mode === "quick") { d.quick = false; d.mode = "quick"; } }
  if (ctx.url) d.fields.url = ctx.url;
  if (mode === "source" && ctx.text) d.body = "> " + ctx.text.replace(/\n/g, "\n> ");
  if (mode === "source" && ctx.url) {
    d.fields.accessed = new Date().toISOString().slice(0, 10);
    d.fields.provenance = `Captured from the web page at this address on ${d.fields.accessed}; details not yet checked against the original.`;
  }
  if (mode === "quick" && ctx.url && !ctx.title) d.body = (ctx.text ? ctx.text + "\n" : "") + ctx.url;
  if (ctx.file) {
    try { const r = await API.get("records/" + ctx.file); d.filed.push({ id: r.record.id, title: r.record.title, kind: r.record.kindTitle, relation: ["theory", "framework", "concept"].includes(d.kind) ? "appliesTo" : "partOf" }); } catch (_) {}
  }
  if (!isEmpty(d)) d.updatedAt = Date.now();
  await load(d);
  if (!isEmpty(d)) touch();
  const first = $("#editor textarea, #editor input");
  if (first) first.focus();
}

// ---------- pairing and start ----------
function showPairing(msg) {
  $("#pairing").hidden = false;
  if (msg) $("#pair-error").textContent = msg;
}

async function start() {
  if ("serviceWorker" in navigator) navigator.serviceWorker.register("sw.js").catch(() => {});
  await Drafts.open().catch(() => {});
  const params = new URLSearchParams(location.hash.slice(1));
  if (location.hash) history.replaceState(null, "", location.pathname);

  if (params.get("pair")) {
    try {
      const r = await API.post("pair", { code: params.get("pair"), name: (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || "Browser" });
      API.token = r.token;
      localStorage.setItem("cortex.token", r.token);
    } catch (e) {
      if (!API.token) return showPairing(e.offline ? "CORTEX is not reachable. Is it running?" : e.message);
    }
  }
  if (!API.token) return showPairing();
  try {
    await API.get("me");
    vocab = await API.get("vocabulary");
    localStorage.setItem("cortex.vocab", JSON.stringify(vocab));
  } catch (e) {
    if (!API.token) return;          // 401 already showed pairing
    note("CORTEX is not reachable. You can keep writing: everything is kept as an offline draft and saved when CORTEX is back.", true);
  }

  if (await handleLink(params)) return void flushOthers();
  const drafts = (await Drafts.all()).filter(unsynced);
  if (drafts.length) { await load(drafts[0]); note(`Restored ${drafts.length === 1 ? "an offline draft" : drafts.length + " offline drafts"} not yet saved to CORTEX.`); }
  else if (localStorage.getItem("cortex.last")) await openRecord(localStorage.getItem("cortex.last"), true);
  else await startNew("quick");
  flushOthers();
}

/** Opens what a link asks for (#open, #article, #mode…); false when it asks for nothing. */
async function handleLink(params) {
  if (params.get("view") === "hub") { const to = params.get("tab"), piece = params.get("piece");
    location.replace("hub.html" + (to ? "#" + encodeURIComponent(to) + (piece ? "&piece=" + encodeURIComponent(piece) : "") : ""));
    return true;  }
  if (params.get("article")) {
    try {
      const a = await API.get("articles/" + encodeURIComponent(params.get("article")));
      const target = a.manuscript || a.publication;
      if (target) { await openRecord(target.id); return true; }
    } catch (e) { note("No manuscript found for that article: " + e.message, true); }
  }
  if (params.get("open")) { await openRecord(params.get("open")); return true; }
  if (params.get("mode") || params.get("text") || params.get("url") || params.get("file")) {
    await startNew(params.get("mode") || "quick", { text: params.get("text"), title: params.get("title"), url: params.get("url"), file: params.get("file") });
    return true;
  }
  return false;
}

// ---------- wiring ----------
document.addEventListener("DOMContentLoaded", () => {
  $("#open-btn").onclick = openDialog;
  $("#file-btn").onclick = fileDialog;
  $("#new-btn").onclick = () => startNew(doc && !doc.recordID ? doc.mode : "quick");
  $("#panel-btn").onclick = () => { const off = $("#app").classList.toggle("no-panel"); $("#panel-btn").setAttribute("aria-pressed", String(!off)); };
  document.querySelectorAll(".tabs button").forEach((b) => (b.onclick = () => setTab(b.dataset.tab)));
  if (matchMedia("(max-width: 820px)").matches) $("#app").classList.add("no-panel");
  document.addEventListener("keydown", (e) => {
    const mod = e.metaKey || e.ctrlKey;
    if (mod && e.key === "s") { e.preventDefault(); sync(); }
    else if (mod && e.key === "o") { e.preventDefault(); openDialog(); }
    else if (mod && e.key === "\\") { e.preventDefault(); $("#panel-btn").click(); }
    else if (mod && e.shiftKey && e.key.toLowerCase() === "n") { e.preventDefault(); startNew("quick"); }
  });
  window.addEventListener("online", () => { sync(); flushOthers(); });
  // A link opened while Composer is already open in this tab.
  window.addEventListener("hashchange", async () => {
    const params = new URLSearchParams(location.hash.slice(1));
    if (!location.hash) return;
    history.replaceState(null, "", location.pathname);
    if (params.get("pair") && !API.token) return void location.reload();
    if (API.token) handleLink(params);
  });
  window.addEventListener("beforeunload", () => { if (doc) Drafts.put(doc); });
  document.addEventListener("visibilitychange", () => { if (document.hidden && doc) { Drafts.put(doc); if (unsynced(doc)) sync(); } });
  setInterval(poll, 5000);
  start();
});
