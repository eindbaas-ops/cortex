// CORTEX hub: news, saved pages, a map of everything, channel texts and sources.
// A client of the private CORTEX API (docs/API.md, "News hub"). All page text is inserted as text, never as HTML.
"use strict";

const $ = (s, el = document) => el.querySelector(s);
function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith("on") && typeof v === "function") el.addEventListener(k.slice(2), v);
    else if (k === "class") el.className = v;
    else if (k === "value") el.value = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false) el.append(kid.nodeType ? kid : String(kid));
  return el;
}
const debounce = (fn, ms) => { let t; return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); }; };
const wait = (ms) => new Promise((ok) => setTimeout(ok, ms));
const token = () => localStorage.getItem("cortex.token");
const safeLink = (u) => (/^https?:\/\//i.test(u || "") ? u : null);

async function request(method, path, body) {
  const headers = { Authorization: "Bearer " + token() };
  if (body !== undefined) headers["Content-Type"] = "application/json";
  let res;
  try { res = await fetch("/api/v1/" + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body), cache: "no-store" }); }
  catch (_) { throw new Error("CORTEX is not reachable. Is it running?"); }
  if (res.status === 401) { localStorage.removeItem("cortex.token"); $("#pairing").hidden = false; }
  return res;
}
async function api(method, path, body) {
  const res = await request(method, path, body);
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new Error((data && data.error) || res.statusText);
  return data;
}
const get = (p) => api("GET", p), post = (p, b = {}) => api("POST", p, b), put = (p, b) => api("PUT", p, b);

let noteTimer;
function note(text, warn, action) {
  const n = $("#note");
  n.className = "banner" + (warn ? " warn" : "");
  n.replaceChildren(h("span", {}, text), action || "", h("button", { class: "quiet", onclick: () => (n.hidden = true) }, "Dismiss"));
  n.hidden = false;
  clearTimeout(noteTimer);
  if (!warn) noteTimer = setTimeout(() => (n.hidden = true), 7000);
}
/** Runs something a person asked for and says so when it fails. */
const act = (fn) => async (e) => {
  if (e && e.preventDefault) e.preventDefault();
  const b = e && e.currentTarget && e.currentTarget.tagName === "BUTTON" ? e.currentTarget : null;
  if (b) b.disabled = true;
  try { await fn(e); } catch (err) { note(err.message, true); } finally { if (b) b.disabled = false; }
};

// ---------- pictures ----------
// Pictures come through CORTEX (which fetches and checks them), so reading news here does not tell the sites about you.
const pictures = new Map();
async function loadPicture(img) {
  const id = img.dataset.item;
  if (!pictures.has(id)) pictures.set(id, (async () => {
    for (const pause of [900, 1800, 4000, 8000, 0]) {
      const res = await request("GET", `news/items/${id}/image`);
      if (res.status === 200) {
        const blob = await res.blob();
        return new Promise((ok) => { const r = new FileReader(); r.onload = () => ok(r.result); r.onerror = () => ok(null); r.readAsDataURL(blob); });
      }
      if (res.status !== 202 || !pause) return null;
      await wait(pause);
    }
  })().catch(() => null));
  const src = await pictures.get(id);
  if (src) img.src = src; else img.remove();
}
const seen = new IntersectionObserver((es) => { for (const e of es) if (e.isIntersecting) { seen.unobserve(e.target); loadPicture(e.target); } }, { rootMargin: "300px" });
function picture(id) {
  const img = h("img", { class: "pic", alt: "", "data-item": id, src: "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==" });
  img.addEventListener("error", () => img.remove());
  seen.observe(img);
  return img;
}

// ---------- words about time ----------
const dayKey = (d) => new Date(d).toDateString();
function dayName(d) {
  const t = new Date(), y = new Date(Date.now() - 864e5);
  if (dayKey(d) === t.toDateString()) return "Today";
  if (dayKey(d) === y.toDateString()) return "Yesterday";
  return new Date(d).toLocaleDateString([], { weekday: "long", day: "numeric", month: "long" });
}
function ago(d) {
  const m = Math.max(0, Math.round((Date.now() - new Date(d)) / 6e4));
  if (m < 60) return m < 2 ? "just now" : m + " min ago";
  if (m < 1440) return Math.round(m / 60) + " h ago";
  return new Date(d).toLocaleDateString([], { day: "numeric", month: "short" });
}

// ---------- shell ----------
const VIEWS = [["news", "News"], ["radars", "Radars"], ["saved", "Saved"], ["map", "Map"], ["channels", "Channels"], ["sources", "Sources"]];
let view = "news", stopView = null;
const alive = (v) => view === v;

function show(v) {
  view = VIEWS.some((x) => x[0] === v) ? v : "news";
  if (stopView) { stopView(); stopView = null; }
  closeReader();
  $("#note").hidden = true;
  history.replaceState(null, "", "#" + view);
  $("#views").replaceChildren(...VIEWS.map(([id, label]) => h("button", { class: id === view ? "on" : "", "aria-current": id === view ? "page" : null, onclick: () => show(id) }, label)));
  const root = $("#view");
  root.scrollTop = 0;
  root.replaceChildren(h("div", { class: "page muted" }, "Loading…"));
  ({ news: newsView, radars: radarsView, saved: savedView, map: mapView, channels: channelsView, sources: sourcesView })[view](root)
    .catch((e) => root.replaceChildren(h("div", { class: "empty" }, h("h2", {}, "This could not be loaded"), h("p", {}, e.message))));
}

// ---------- news ----------
const MODELS = "New AI models";
const TOPIC_ORDER = ["AI releases", "AI news", "Tech", "Security", "Rules"];
let news = null, filter = localStorage.getItem("hub.filter") || "all", query = "", shown = 60;

/** One card per story: the newest headline that is not a bare model listing, with the others behind it. */
function stories(items) {
  const by = new Map();
  for (const i of items) { if (!by.has(i.story)) by.set(i.story, []); by.get(i.story).push(i); }
  return [...by.values()].map((all) => {
    const main = all.find((i) => i.feedTitle !== MODELS) || all[0];
    return { main, others: all.filter((i) => i !== main), at: main.published };
  }).sort((a, b) => (a.at < b.at ? 1 : -1));
}
function watchMatches(w, i) {
  const text = (i.title + " " + i.summary + " " + i.author).toLowerCase();
  return w.words.toLowerCase().split(",").some((x) => text.includes(x.trim()));
}
function visible() {
  let items = news.items;
  if (filter.startsWith("w:")) { const w = news.watches.find((x) => "w:" + x.id === filter); items = w ? items.filter((i) => watchMatches(w, i)) : items; }
  else if (filter !== "all") items = items.filter((i) => i.topic === filter);
  const q = query.trim().toLowerCase();
  if (q) items = items.filter((i) => q.split(/\s+/).every((x) => (i.title + " " + i.summary + " " + i.feedTitle).toLowerCase().includes(x)));
  return items;
}

async function newsView(root) {
  news = await get("news");
  if (!alive("news")) return;
  drawNews(root);
  const timer = setInterval(async () => {
    if (document.hidden || !$("#reader").hidden) return;
    const before = news.items.length ? news.items[0].id : "", was = news.refreshing;
    const fresh = await get("news").catch(() => null);
    if (!fresh || !alive("news")) return;
    news = fresh;
    // Never moves the page under someone who is reading further down.
    if (root.scrollTop < 200 && ((fresh.items[0] || {}).id !== before || was !== fresh.refreshing)) drawNews(root);
  }, news.refreshedAt ? 60000 : 3000);
  stopView = () => clearInterval(timer);
}

function drawNews(root) {
  const topics = [...new Set(news.items.map((i) => i.topic).filter(Boolean))]
    .sort((a, b) => (TOPIC_ORDER.indexOf(a) + 1 || 99) - (TOPIC_ORDER.indexOf(b) + 1 || 99) || a.localeCompare(b));
  if (filter !== "all" && !topics.includes(filter) && !news.watches.some((w) => "w:" + w.id === filter)) filter = "all";
  const pick = (id, label, cls) => h("button", { class: (cls || "") + (filter === id ? " on" : ""), "aria-pressed": String(filter === id),
    onclick: () => { filter = id; shown = 60; localStorage.setItem("hub.filter", id); drawNews(root); } }, label);
  const search = h("input", { type: "search", placeholder: "Search the news", value: query, "aria-label": "Search the news",
    oninput: debounce((e) => { query = e.target.value; shown = 60; fill(); }, 200) });
  const body = h("div");
  const status = news.refreshing ? "Fetching…" : news.refreshedAt ? "Updated " + ago(news.refreshedAt) : "Fetching for the first time…";
  const bar = h("div", { class: "filters" }, pick("all", "Everything"), ...topics.map((t) => pick(t, t)), ...news.watches.map((w) => pick("w:" + w.id, w.name, "watch")),
    h("span", { class: "spacer" }), search,
    h("span", { class: "muted" }, status), news.failing ? h("button", { onclick: () => show("sources") }, `${news.failing} source${news.failing > 1 ? "s" : ""} failing`) : null,
    h("button", { onclick: act(async () => { await post("news/refresh"); await wait(2500); news = await get("news"); if (alive("news")) drawNews(root); }) }, "Refresh"));

  function fill() {
    const items = visible();
    const releases = news.items.filter((i) => i.feedTitle === MODELS).slice(0, 9);
    const rail = releases.length && ["all", "AI releases", "AI news"].includes(filter) && !query;
    // The listing has its own column; as cards they would crowd out the articles.
    const list = stories(rail ? items.filter((i) => i.feedTitle !== MODELS) : items);
    if (!list.length) {
      body.replaceChildren(h("div", { class: "empty" }, h("h2", {}, news.items.length ? "Nothing matches" : "Fetching your first news"),
        h("p", {}, news.items.length ? "Try another word or topic." : "This takes a few seconds. The page fills by itself.")));
      return;
    }
    const grid = h("div", { class: "stories" });
    // The lead is today's most widely covered story; with a filter on, order is simply by time.
    const recent = list.filter((s) => Date.now() - new Date(s.at) < 864e5 && s.main.image);
    const lead = filter === "all" && !query ? recent.sort((a, b) => outlets(b) - outlets(a) || (a.at < b.at ? 1 : -1))[0] : null;
    if (lead) grid.append(storyCard(lead, true));
    let day = "";
    for (const s of list.filter((s) => s !== lead).slice(0, shown)) {
      if (dayKey(s.at) !== day) { day = dayKey(s.at); grid.append(h("div", { class: "day" }, dayName(s.at))); }
      grid.append(storyCard(s));
    }
    const more = list.length > shown + 1 ? h("p", {}, h("button", { onclick: () => { shown += 60; fill(); } }, "Show more")) : null;
    body.replaceChildren(h("div", { class: "news" + (rail ? "" : " single") }, h("div", {}, grid, more), rail ? h("aside", { class: "rail" },
      h("h2", {}, "Newest AI models"), h("div", { class: "muted" }, "Every model as it becomes available on OpenRouter"),
      h("ol", {}, ...releases.map((i) => h("li", {}, h("button", { onclick: () => openItem(i) }, h("span", { class: "n" }, i.title),
        h("span", { class: "f" }, ago(i.published) + (i.summary.includes(". ") ? " · " + i.summary.split(". ")[0] : ""))))))) : null));
  }
  fill();
  root.replaceChildren(h("div", { class: "page" }, bar, body));
}
const outlets = (s) => new Set([s.main, ...s.others].map((i) => i.feedTitle)).size;

function storyCard(s, lead) {
  const i = s.main;
  const names = [...new Set(s.others.map((o) => o.feedTitle).filter((n) => n !== i.feedTitle))];
  const card = h("article", { class: "story" + (lead ? " lead" : "") + (i.read ? " read" : "") });
  card.append(h("button", { class: "open", onclick: () => { card.classList.add("read"); openItem(i, s.others); } }, i.image ? picture(i.id) : null,
    h("span", {}, h("h3", {}, i.title), i.summary && (lead || !i.image) ? h("p", {}, i.summary) : null)));
  card.append(h("div", { class: "by" }, `${i.feedTitle} · ${ago(i.published)}`));
  if (names.length) card.append(h("div", { class: "also" }, "Also in " + names.join(", ")));
  card.append(actions(i, () => { card.remove(); }));
  return card;
}

/** Keep, write, hide: the same three on every item. */
function actions(i, onHide) {
  const box = h("div", { class: "acts" });
  const draw = () => box.replaceChildren(
    h("button", { class: "link", onclick: act(async () => { await write(i.id); }) }, "Write on this"),
    h("button", { class: "link", onclick: act(async () => {
      if (i.recordID) { await post(`news/items/${i.id}/unkeep`); i.recordID = null; }
      else { i.recordID = (await post(`news/items/${i.id}/keep`)).recordID; }
      draw();
    }) }, i.recordID ? "Bookmarked ✓" : "Bookmark"),
    h("button", { class: "link", onclick: act(() => mapItem(i, draw)) }, mappedCount(i) ? `Mapped ✓ ${mappedCount(i)}` : "Map to existing node"),
    onHide ? h("button", { class: "link", onclick: act(async () => { await put("news/items/" + i.id, { hidden: true }); i.hidden = true; news.items = news.items.filter((x) => x.id !== i.id); onHide(); }) }, "Hide") : "");
  draw();
  return box;
}

const mappedCount = (i) => (news && news.mapped && news.mapped[i.id]) || 0;

// ---------- mapping an article to something already on the map ----------
const HOW = [["related", "is related to"], ["supports", "supports"], ["contradicts", "contradicts"], ["informs", "informs"]];
const wordsOf = (t) => new Set((t || "").toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((w) => w.length > 3 && !COMMON.has(w)));
const COMMON = new Set("with from that this have will your what when they their into more than over about after says said does voor naar niet maar door deze zijn wordt heeft over".split(" "));

async function mapItem(i, changed) {
  const [data, first] = await Promise.all([get("news/map"), get(`news/items/${i.id}/links`)]);
  let state = first, q = "";
  const topic = wordsOf(i.title + " " + i.summary);
  // Without a search, what shares words with the article comes first, then what was changed last.
  const nodes = data.nodes.map((n, at) => ({ ...n, at, near: [...wordsOf(n.title)].filter((w) => topic.has(w)).length })).sort((a, b) => b.near - a.near || a.at - b.at);
  const how = h("select", { "aria-label": "How this article connects" }, ...HOW.map(([v, t]) => h("option", { value: v }, t)));
  const search = h("input", { type: "search", placeholder: "Search your map", "aria-label": "Search your map", oninput: (e) => { q = e.target.value.trim().toLowerCase(); draw(); } });
  const linked = h("div", { class: "linked" }), list = h("div", { class: "nodes" });
  const box = h("dialog", { class: "picker", "aria-labelledby": "picker-title" },
    h("div", { class: "head" }, h("h2", { id: "picker-title" }, "Map to existing node"), h("button", { onclick: () => box.close() }, "Done")),
    h("p", { class: "muted" }, i.title), linked,
    h("div", { class: "find" }, h("label", {}, "This article ", how), search), list,
    h("div", { class: "foot" }, h("span", { class: "muted" }, "Looking for a concept in the Ontology Explorer?"), h("button", { onclick: act(async () => { box.close(); await linkInExplorer(i); }) }, "Link it there")));
  function update(s) {
    state = s;
    i.recordID = s.recordID;
    if (news) { news.mapped = news.mapped || {}; news.mapped[i.id] = s.links.length; const x = news.items.find((n) => n.id === i.id); if (x) x.recordID = s.recordID; }
    changed();
    draw();
  }
  function draw() {
    linked.replaceChildren(...state.links.map((l) => h("div", {}, h("span", {}, l.label + " ", h("strong", {}, l.title)),
      l.removable ? h("button", { class: "link", "aria-label": "Remove the connection to " + l.title, onclick: act(async () => update(await post(`news/items/${i.id}/links/remove`, { link: l.link }))) }, "Remove") : null)),
      state.links.length ? h("button", { class: "link", onclick: () => { box.close(); mapFocus = state.recordID; show("map"); } }, "Show on the map") : "");
    const taken = new Set([state.recordID, ...state.links.map((l) => l.id)]);
    const hits = nodes.filter((n) => !taken.has(n.id) && q.split(/\s+/).every((w) => (n.title + " " + n.kindTitle + " " + n.host).toLowerCase().includes(w)));
    list.replaceChildren(...hits.slice(0, 60).map((n) => h("button", { onclick: act(async () => update(await post(`news/items/${i.id}/links`, { to: n.id, relation: how.value }))) },
      h("span", { class: "dot " + n.group }), h("span", { class: "n" }, n.title), h("span", { class: "muted" }, n.kindTitle))),
      hits.length ? "" : h("p", { class: "muted" }, nodes.length ? "Nothing on your map matches." : "Your map is still empty."),
      hits.length > 60 || data.total > data.nodes.length ? h("p", { class: "muted" }, "Search to narrow this down.") : "");
  }
  box.addEventListener("click", (e) => { if (e.target === box) box.close(); });
  box.addEventListener("close", () => box.remove());
  draw();
  document.body.append(box);
  box.showModal();
  search.focus();
}

/** Fetches the article (if it was not yet), then opens a draft that quotes and cites it. */
async function write(id) {
  note("Fetching the article and opening a draft…");
  await articleOf(id);
  const d = await post(`news/items/${id}/draft`);
  location.href = "./#open=" + d.manuscript;
}
async function articleOf(id, onWait) {
  let r = await get("news/items/" + id);
  if (r.article.state === "" || r.article.state === "failed") r = await post(`news/items/${id}/fetch`);
  for (let n = 0; r.article.state === "waiting" && n < 45; n++) { if (onWait) onWait(r); await wait(n < 6 ? 350 : 1000); r = await get("news/items/" + id); }
  return r;
}

// ---------- reader ----------
let reading = null, returnTo = null;
function closeReader() { reading = null; $("#reader").hidden = true; if (returnTo && document.contains(returnTo)) returnTo.focus(); returnTo = null; }

function articleBody(text) {
  return text.split("\n\n").map((p) => p.startsWith("### ") ? h("h3", {}, p.slice(4)) : p.startsWith("## ") ? h("h2", {}, p.slice(3))
    : p.startsWith("> ") ? h("blockquote", {}, p.slice(2)) : p.startsWith("- ") ? h("p", {}, "• " + p.slice(2)) : h("p", {}, p));
}

async function openItem(i, others = []) {
  if (!returnTo) returnTo = document.activeElement;
  reading = i.id;
  const box = $("#reader");
  const text = h("div", {}, h("p", { class: "muted" }, "Fetching the article…"));
  box.replaceChildren(
    h("div", { class: "top" }, h("button", { class: "primary", onclick: act(() => write(i.id)) }, "Write on this"), actions(i), h("span", { class: "spacer" }),
      h("a", { class: "button", href: safeLink(i.url), target: "_blank", rel: "noopener noreferrer" }, "Original"), h("button", { id: "close-reader", onclick: closeReader }, "Close")),
    h("div", { class: "body" }, h("h1", {}, i.title),
      h("div", { class: "by" }, [i.feedTitle, i.author, new Date(i.published).toLocaleString([], { dateStyle: "medium", timeStyle: "short" })].filter(Boolean).join(" · ")),
      text,
      others.length ? h("div", { class: "also-list" }, h("strong", {}, "The same story elsewhere"), ...others.map((o) => h("button", { onclick: () => openItem(o) }, `${o.feedTitle}: ${o.title}`))) : null));
  box.hidden = false;
  $("#close-reader").focus();
  // The top bar already has the main action, so the shared set shows without it.
  $(".top .acts button", box).remove();
  if (!i.read) { i.read = true; put("news/items/" + i.id, { read: true }).catch(() => {}); }
  try {
    const r = await articleOf(i.id);
    if (reading !== i.id) return;
    if (r.article.state === "ok") text.replaceChildren(...articleBody(r.article.text));
    else text.replaceChildren(...(r.item.summary ? [h("p", {}, r.item.summary)] : []),
      h("p", { class: "muted" }, (r.article.error || "The article is taking too long.") + " You can still write on it, or open the original."));
  } catch (e) { if (reading === i.id) text.replaceChildren(h("p", {}, i.summary), h("p", { class: "muted" }, e.message)); }
}

// ---------- radars ----------
// Standing questions with their own sources. A finding waits here until you make it research, an opportunity, or nothing.
let radarOn = localStorage.getItem("hub.radar") || "all", radarCut = "all", radarShown = 30;
const CUTS = [["all", "Waiting"], ["soon", "Closing soon"], ["researched", "Researched"], ["live", "From live sources"], ["done", "Decided"]];
const daysLeft = (s) => (s.deadline ? (new Date(s.deadline) - Date.now()) / 864e5 : null);
const inCut = {
  all: (s) => s.state === "new", soon: (s) => s.state === "new" && s.deadline && daysLeft(s) >= 0 && daysLeft(s) <= 30,
  researched: (s) => s.state === "new" && !!s.why, live: (s) => s.state === "new" && !s.why, done: (s) => s.state !== "new",
};
function closes(s) {
  const d = daysLeft(s);
  if (d === null) return null;
  const on = new Date(s.deadline).toLocaleDateString([], { day: "numeric", month: "short", year: "numeric" });
  if (d < 0) return h("span", { class: "due past" }, "Closed " + on);
  const n = Math.round((new Date(s.deadline).setHours(0, 0, 0, 0) - new Date().setHours(0, 0, 0, 0)) / 864e5);
  return h("span", { class: "due" + (n <= 14 ? " near" : "") }, `Closes ${n === 0 ? "today" : n === 1 ? "tomorrow" : `in ${n} days`} · ${on}${s.movedFrom ? ", moved from " + new Date(s.movedFrom).toLocaleDateString([], { day: "numeric", month: "short" }) : ""}`);
}

async function radarsView(root) {
  let data = await get("news/radars");
  if (!alive("radars")) return;
  const left = h("nav", { class: "pieces radarlist", "aria-label": "Radars" }), right = h("div");
  const reload = async () => { data = await get("news/radars"); if (alive("radars")) draw(); };
  if (!data.radars.some((r) => r.id === radarOn)) radarOn = "all";
  const waiting = (id) => data.signals.filter((s) => s.state === "new" && (id === "all" || s.radar === id)).length;
  const pick = (id, name) => h("button", { class: radarOn === id ? "on" : "", "aria-current": radarOn === id ? "true" : null, onclick: () => { radarOn = id; radarShown = 30; localStorage.setItem("hub.radar", id); draw(); } },
    h("span", { class: "n" }, name), h("span", { class: "muted" }, waiting(id)));
  function draw() {
    if (!data.radars.length) {
      root.replaceChildren(h("div", { class: "empty" }, h("h2", {}, "No radars yet"), h("p", {}, "A radar is a question you keep asking: which tenders fit, what was released, which funding opens. Give it words and sources, and what it finds waits here."),
        h("button", { class: "primary", onclick: () => editRadar(null, data, reload) }, "Make a radar")));
      return;
    }
    const names = new Map(data.radars.map((r) => [r.id, r.name])), radar = data.radars.find((r) => r.id === radarOn);
    left.replaceChildren(pick("all", "All radars"), ...data.radars.map((r) => pick(r.id, r.name)), h("button", { class: "link", onclick: () => editRadar(null, data, reload) }, "New radar"));
    const mine = data.signals.filter((s) => radarOn === "all" || s.radar === radarOn);
    const list = mine.filter(inCut[radarCut]);
    if (radarCut === "soon") list.sort((a, b) => (a.deadline < b.deadline ? -1 : 1));
    const feeds = radar ? data.feeds.filter((f) => radar.feeds.includes(f.id)) : [], bad = feeds.filter((f) => f.enabled && f.lastError);
    right.replaceChildren(...[
      h("div", { class: "radarhead" }, h("h2", {}, radar ? radar.name : "All radars"), radar ? h("button", { onclick: () => editRadar(radar, data, reload) }, "Edit radar") : null),
      radar && radar.question ? h("p", {}, radar.question) : null,
      radar ? h("p", { class: "muted" }, feeds.length ? "Reads " + feeds.map((f) => f.title).join(", ") + "." : "No live sources yet.",
        bad.length ? h("span", { class: "bad" }, " Not answering: " + bad.map((f) => `${f.title} (${f.lastError})`).join("; ")) : null) : null,
      radar && radar.places.length ? h("p", { class: "muted" }, "Look at by hand: ", ...radar.places.flatMap((p, n) => [n ? ", " : "", safeLink(p.url) ? h("a", { href: p.url, target: "_blank", rel: "noopener noreferrer" }, p.title) : p.title])) : null,
      h("div", { class: "filters" }, ...CUTS.map(([id, label]) => h("button", { class: radarCut === id ? "on" : "", "aria-pressed": String(radarCut === id), onclick: () => { radarCut = id; radarShown = 30; draw(); } }, `${label} ${mine.filter(inCut[id]).length}`)),
        h("span", { class: "spacer" }), h("span", { class: "muted" }, data.refreshing ? "Fetching…" : data.refreshedAt ? "Updated " + ago(data.refreshedAt) : ""),
        h("button", { onclick: act(async () => { await post("news/refresh"); await wait(4000); await reload(); }) }, "Refresh")),
      ...list.slice(0, radarShown).map((s) => signalCard(s, radarOn === "all" ? names.get(s.radar) : null, (next) => { data.signals = data.signals.map((x) => (x.id === next.id ? next : x)); draw(); })),
      list.length ? "" : h("p", { class: "muted" }, radarCut === "done" ? "Nothing decided yet." : "Nothing here right now."),
      list.length > radarShown ? h("p", {}, h("button", { onclick: () => { radarShown += 30; draw(); } }, "Show more")) : null].filter(Boolean));
    root.replaceChildren(h("div", { class: "page" }, h("div", { class: "channels" }, left, right)));
  }
  draw();
}

function signalCard(s, radar, changed) {
  const decide = (path, body) => act(async () => changed(await post(`news/signals/${s.id}/${path}`, body)));
  const done = { research: "Kept as research", opportunity: "Saved as an opportunity", dismissed: "Dismissed" }[s.state];
  const open = act(async () => openItem(s.itemID ? (await get("news/items/" + s.itemID).catch(() => post("news/items", { url: s.url }))).item : (await post("news/items", { url: s.url })).item));
  return h("article", { class: "signal" },
    h("div", { class: "by" }, [radar, s.source, s.published ? ago(s.published) : null].filter(Boolean).join(" · "), closes(s)),
    h("h3", {}, h("button", { onclick: open }, s.title)),
    s.why ? h("p", {}, s.why) : s.summary ? h("p", { class: "muted short" }, s.summary) : null,
    s.next ? h("p", {}, h("strong", {}, "Next step: "), s.next) : null,
    s.uncertain ? h("p", { class: "muted" }, h("strong", {}, "Not certain: "), s.uncertain) : null,
    !s.why && s.matched.length ? h("p", { class: "muted" }, "Found because it mentions " + s.matched.join(", ") + ".") : null,
    h("div", { class: "acts" }, ...(s.state === "new"
      ? [h("button", { onclick: decide("accept", { kind: "research" }) }, "Research"), h("button", { onclick: decide("accept", { kind: "opportunity" }) }, "Opportunity"), h("button", { onclick: decide("dismiss") }, "Dismiss")]
      : [h("span", { class: "muted" }, done), s.recordID ? h("a", { href: "./#open=" + s.recordID }, "Open in Composer") : h("button", { class: "link", onclick: decide("restore") }, "Put back")]),
      safeLink(s.url) ? h("a", { href: s.url, target: "_blank", rel: "noopener noreferrer" }, "Original") : null));
}

function editRadar(r, data, done) {
  const field = (label, hint, value, rows) => { const el = rows ? h("textarea", { rows, value: value || "" }) : h("input", { type: "text", value: value || "" }); return [el, h("label", {}, h("strong", {}, label), hint ? h("span", { class: "muted" }, hint) : null, el)]; };
  const [name, nameRow] = field("Name", "", r && r.name);
  const [question, questionRow] = field("What are you looking for?", "", r && r.question, 2);
  const [strong, strongRow] = field("Telling words", "One of these is enough. Commas between them; end with * to include longer words.", r && r.strong, 3);
  const [words, wordsRow] = field("Other words", "It takes two of these.", r && r.words, 3);
  const [without, withoutRow] = field("Leave out anything with", "", r && r.without, 2);
  const follow = new Set(r ? r.feeds : []);
  const feeds = data.feeds.filter((f) => f.enabled || follow.has(f.id));
  const extra = h("input", { type: "text", inputmode: "url", placeholder: "Add a site, feed or jobs.ashbyhq.com board", "aria-label": "Add a source" });
  const save = h("button", { class: "primary" }, "Save radar");
  const box = h("dialog", { class: "picker radaredit", "aria-labelledby": "radar-title" }, h("form", { onsubmit: act(async () => {
    save.disabled = true; save.textContent = "Saving…";
    try {
      const body = { name: name.value, question: question.value, strong: strong.value, words: words.value, without: without.value, feeds: [...follow], places: r ? r.places : [] };
      const kept = r ? await put("news/radars/" + r.id, body) : await post("news/radars", body);
      if (extra.value.trim()) {
        save.textContent = "Looking for its feed…";
        const { job } = await post("news/feeds", { url: extra.value, radar: kept.id });
        r = kept; // a second try changes this radar instead of making another
        for (let n = 0, j = {}; j.state !== "ok"; n++) { if (n > 60) throw new Error("The site did not answer in time."); await wait(700); j = await get("news/feeds/jobs/" + job); if (j.state === "failed") throw new Error(j.error); }
      }
      radarOn = kept.id;
      box.close();
      await done();
    } catch (e) { problem.textContent = e.message; } finally { save.disabled = false; save.textContent = "Save radar"; }
  }) },
    h("div", { class: "head" }, h("h2", { id: "radar-title" }, r ? "Edit radar" : "New radar"), h("button", { type: "button", onclick: () => box.close() }, "Cancel")),
    nameRow, questionRow, strongRow, wordsRow, withoutRow,
    h("fieldset", {}, h("legend", {}, "Sources"), ...feeds.map((f) => h("label", { class: "check" }, h("input", { type: "checkbox", checked: follow.has(f.id), onchange: (e) => { e.target.checked ? follow.add(f.id) : follow.delete(f.id); } }), `${f.title}`, h("span", { class: "muted" }, f.topic)))),
    extra));
  const problem = h("span", { class: "bad", role: "alert" });
  box.firstChild.append(h("div", { class: "foot" }, r ? h("button", { type: "button", class: "link", onclick: act(async (e) => {
    const b = e.currentTarget;
    if (!b.dataset.sure) { b.dataset.sure = "1"; b.textContent = "Remove this radar and its findings?"; return; }
    await post(`news/radars/${r.id}/remove`); radarOn = "all"; box.close(); await done();
  }) }, "Remove radar") : h("span"), problem, save));
  box.addEventListener("close", () => box.remove());
  document.body.append(box);
  box.showModal();
  name.focus();
}

// ---------- saved ----------
let savedFilter = "all";
async function savedView(root) {
  const all = await get("news/saved");
  if (!alive("saved")) return;
  if (!all.length) {
    root.replaceChildren(h("div", { class: "empty" }, h("h2", {}, "Nothing saved yet"), h("p", {}, "Bookmark something in News, paste a link above, or clip a page with the browser clipper. It all lands here.")));
    return;
  }
  const names = { all: "Everything", source: "Clippings and sources", weblink: "Bookmarks", quotation: "Quotations" };
  const kinds = ["all", ...["source", "weblink", "quotation"].filter((k) => all.some((r) => r.kind === k))];
  let q = "";
  const grid = h("div", { class: "gallery" });
  const bar = h("div", { class: "filters" });
  const draw = () => {
    bar.replaceChildren(...kinds.map((k) => h("button", { class: savedFilter === k ? "on" : "", "aria-pressed": String(savedFilter === k), onclick: () => { savedFilter = k; draw(); } },
      `${names[k]} ${k === "all" ? all.length : all.filter((r) => r.kind === k).length}`)), h("span", { class: "spacer" }), search);
    const list = all.filter((r) => (savedFilter === "all" || r.kind === savedFilter) && (r.title + r.excerpt + r.host + r.tags.join(" ")).toLowerCase().includes(q));
    let month = "";
    grid.replaceChildren(...list.flatMap((r) => {
      const m = new Date(r.createdAt).toLocaleDateString([], { month: "long", year: "numeric" });
      const head = m !== month ? [h("div", { class: "day" }, m)] : [];
      month = m;
      return [...head, clip(r, () => { all.splice(all.indexOf(r), 1); draw(); })];
    }));
    if (!list.length) grid.append(h("p", { class: "muted" }, "Nothing matches."));
  };
  const search = h("input", { type: "search", placeholder: "Search saved pages", "aria-label": "Search saved pages", oninput: debounce((e) => { q = e.target.value.trim().toLowerCase(); draw(); search.focus(); }, 200) });
  if (!kinds.includes(savedFilter)) savedFilter = "all";
  draw();
  root.replaceChildren(h("div", { class: "page" }, bar, grid));
}
/** The first lines of a note without its Markdown marks. */
function plain(t) {
  return t.replace(/^[>#\- ]+/gm, "").replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1").replace(/\*\*|__|`/g, "");
}
function clip(r, gone) {
  return h("article", { class: "clip" }, r.itemID ? picture(r.itemID) : null, h("div", { class: "in" },
    h("div", { class: "by" }, [r.host || r.kindTitle, ago(r.createdAt)].join(" · ")),
    h("h3", {}, r.title), r.excerpt ? h("p", {}, plain(r.excerpt)) : null,
    r.usedIn.length ? h("div", { class: "used" }, "Used in ", ...r.usedIn.flatMap((u, n) => [n ? ", " : "", h("a", { href: "./#open=" + u.id }, u.title)])) : null,
    h("div", { class: "acts" },
      r.kind !== "quotation" ? h("button", { class: "link", onclick: act(() => writeSaved(r)) }, "Write on this") : null,
      h("a", { href: "./#open=" + r.id }, "Edit"),
      safeLink(r.url) ? h("a", { href: r.url, target: "_blank", rel: "noopener noreferrer" }, "Original") : null,
      r.kind === "weblink" ? h("button", { class: "link", onclick: act(async () => { await post(`news/saved/${r.id}/archive`); gone(); }) }, "Remove") : null)));
}
/** A saved page with an address is read first, so the draft starts from its text. */
async function writeSaved(r) {
  note("Opening a draft…");
  if (safeLink(r.url)) {
    try {
      const i = await post("news/items", { url: r.url });
      await articleOf(i.item.id);
      const d = await post(`news/items/${i.item.id}/draft`);
      location.href = "./#open=" + d.manuscript;
      return;
    } catch (_) { /* offline or a private address: the saved record itself is enough */ }
  }
  location.href = "./#open=" + (await post("news/draft", { recordID: r.id })).manuscript;
}

// ---------- map ----------
const GROUPS = { pages: ["Pages and clippings", "#b4752e"], writing: ["Writing", "#b03a48"], ideas: ["Ideas and research", "#3d7d8c"], notes: ["Notes", "#8a8f3c"], strategy: ["Strategy", "#7a62a8"] };
let mapFocus = null; // a record to point at when the map opens
async function mapView(root) {
  const data = await get("news/map");
  if (!alive("map")) return;
  if (!data.nodes.length) { root.replaceChildren(h("div", { class: "empty" }, h("h2", {}, "Nothing to draw yet"), h("p", {}, "Save a few pages or write something, and it appears here with its connections."))); return; }
  const canvas = h("canvas", { role: "img", "aria-label": `Map of ${data.nodes.length} records and their connections` });
  const card = h("div", { class: "mapcard", hidden: true });
  const off = new Set();
  const legend = h("div", { class: "legend" });
  root.replaceChildren(h("div", { class: "mapwrap" }, canvas, legend, card));

  // Sites with several saved pages become hubs, so clippings gather by where they came from.
  const perHost = {};
  for (const n of data.nodes) if (n.host) perHost[n.host] = (perHost[n.host] || 0) + 1;
  const nodes = data.nodes.map((n) => ({ ...n, r: 5 }));
  for (const [host, c] of Object.entries(perHost)) if (c > 1) nodes.push({ id: "site:" + host, title: host, group: "pages", site: true, r: 4 });
  const byId = new Map(nodes.map((n) => [n.id, n]));
  const edges = data.edges.map((e) => ({ a: byId.get(e.from), b: byId.get(e.to), label: e.label }));
  for (const n of nodes) if (n.host && perHost[n.host] > 1) edges.push({ a: n, b: byId.get("site:" + n.host), site: true });
  const order = Object.keys(GROUPS);
  nodes.forEach((n, i) => {
    const g = (order.indexOf(n.group) / order.length) * Math.PI * 2, spread = 60 + Math.sqrt(i) * 14, a = i * 2.39996;
    n.x = Math.cos(g) * 190 + Math.cos(a) * spread; n.y = Math.sin(g) * 150 + Math.sin(a) * spread; n.vx = n.vy = 0; n.deg = 0;
  });
  for (const e of edges) { e.a.deg++; e.b.deg++; }
  for (const n of nodes) if (!n.site) n.r = 4.5 + Math.min(9, Math.sqrt(n.deg) * 2);

  let heat = 1, scale = 1, ox = 0, oy = 0, picked = null, hover = null, frame = 0, touched = false;
  const on = (n) => !off.has(n.group);
  function step() {
    const act = nodes.filter(on);
    for (let i = 0; i < act.length; i++) for (let j = i + 1; j < act.length; j++) {
      const a = act[i], b = act[j]; let dx = a.x - b.x, dy = a.y - b.y, d2 = dx * dx + dy * dy;
      if (d2 > 90000) continue;
      if (d2 < 1) { dx = (i % 3) - 1 || 1; dy = (j % 3) - 1; d2 = 1; }
      const f = (520 / (d2 + 30)) * heat; a.vx += dx * f * 0.1; a.vy += dy * f * 0.1; b.vx -= dx * f * 0.1; b.vy -= dy * f * 0.1;
    }
    for (const e of edges) if (on(e.a) && on(e.b)) {
      const dx = e.b.x - e.a.x, dy = e.b.y - e.a.y, d = Math.hypot(dx, dy) || 1, f = ((d - 62) / d) * 0.06 * heat;
      e.a.vx += dx * f; e.a.vy += dy * f; e.b.vx -= dx * f; e.b.vy -= dy * f;
    }
    for (const n of act) { if (n.held) { n.vx = n.vy = 0; continue; } n.vx -= n.x * 0.004 * heat; n.vy -= n.y * 0.006 * heat; n.x += n.vx; n.y += n.vy; n.vx *= 0.8; n.vy *= 0.8; }
    heat *= 0.985;
  }
  function fit() {
    const a = nodes.filter(on); if (!a.length) return;
    const xs = a.map((n) => n.x), ys = a.map((n) => n.y), w = canvas.clientWidth, hh = canvas.clientHeight;
    const x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys);
    scale = Math.min(1.7, (w - 160) / (x1 - x0 + 40), (hh - 110) / (y1 - y0 + 40)); ox = w / 2 - ((x0 + x1) / 2) * scale; oy = hh / 2 - ((y0 + y1) / 2) * scale;
  }
  function draw() {
    const dpr = devicePixelRatio || 1, w = canvas.clientWidth, hh = canvas.clientHeight;
    if (canvas.width !== Math.round(w * dpr) || canvas.height !== Math.round(hh * dpr)) { canvas.width = Math.round(w * dpr); canvas.height = Math.round(hh * dpr); }
    const c = canvas.getContext("2d"), css = getComputedStyle(document.documentElement), ink = css.getPropertyValue("--ink"), line = css.getPropertyValue("--faint"), bg = css.getPropertyValue("--bg");
    c.setTransform(dpr, 0, 0, dpr, 0, 0); c.clearRect(0, 0, w, hh);
    const focus = hover || picked, near = new Set(focus ? [focus] : []);
    if (focus) for (const e of edges) { if (e.a === focus) near.add(e.b); if (e.b === focus) near.add(e.a); }
    const P = (n) => [n.x * scale + ox, n.y * scale + oy];
    for (const e of edges) if (on(e.a) && on(e.b)) {
      const hot = focus && (e.a === focus || e.b === focus);
      c.strokeStyle = hot ? ink : line; c.globalAlpha = hot ? 0.8 : focus ? 0.12 : e.site ? 0.25 : 0.5; c.lineWidth = hot ? 1.5 : 1;
      c.beginPath(); c.moveTo(...P(e.a)); c.lineTo(...P(e.b)); c.stroke();
    }
    const labels = [];
    for (const n of nodes) if (on(n)) {
      const [x, y] = P(n); c.globalAlpha = focus && !near.has(n) ? 0.22 : 1; c.beginPath(); c.arc(x, y, n.r * Math.min(1.2, Math.max(0.7, scale)), 0, 7);
      if (n.site) { c.fillStyle = bg; c.strokeStyle = GROUPS.pages[1]; c.lineWidth = 1.5; c.fill(); c.stroke(); } else { c.fillStyle = GROUPS[n.group][1]; c.fill(); }
      if (near.has(n) || (!focus && (n.site || n.deg > 1 || nodes.length < 40 || scale > 1.5))) labels.push([n, x, y]);
    }
    // Labels are placed most connected first and skipped where they would cover one another.
    const boxes = []; c.font = "12px " + css.getPropertyValue("--sans"); c.fillStyle = ink; c.textBaseline = "middle"; c.globalAlpha = 1;
    for (const [n, x, y] of labels.sort((a, b) => (b[0] === focus) - (a[0] === focus) || b[0].deg - a[0].deg)) {
      const t = n.title.length > 34 ? n.title.slice(0, 33) + "…" : n.title, tw = c.measureText(t).width, bx = x + n.r + 5;
      if (boxes.some((b) => bx < b[0] + b[2] && bx + tw > b[0] && Math.abs(y - b[1]) < 14)) continue;
      boxes.push([bx, y, tw]); c.fillText(t, bx, y);
    }
  }
  function loop() { frame = 0; if (heat > 0.02) { step(); if (!touched) fit(); draw(); kick(); } else draw(); }
  function kick() { if (!frame) frame = requestAnimationFrame(loop); }
  // Settled before the first picture, so the map does not swim.
  for (let i = 0; i < Math.min(160, 9e7 / (nodes.length * nodes.length + 1)); i++) step();
  heat = Math.min(heat, 0.05);

  const drawLegend = () => legend.replaceChildren(...order.filter((g) => nodes.some((n) => n.group === g)).map((g) => h("button", { class: off.has(g) ? "off" : "", "aria-pressed": String(!off.has(g)),
    onclick: () => { off.has(g) ? off.delete(g) : off.add(g); heat = 0.4; touched = false; drawLegend(); kick(); } }, h("span", { class: "dot " + g }), `${GROUPS[g][0]} ${nodes.filter((n) => n.group === g && !n.site).length}`)),
    data.total > data.nodes.length ? h("span", { class: "hint" }, `Newest ${data.nodes.length} of ${data.total}`) : "");
  drawLegend();

  const at = (e) => { const r = canvas.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top; let best = null, bd = 16;
    for (const n of nodes) if (on(n)) { const d = Math.hypot(n.x * scale + ox - x, n.y * scale + oy - y) - n.r; if (d < bd) { bd = d; best = n; } } return best; };
  let drag = null;
  canvas.onpointerdown = (e) => { const n = at(e); drag = { n, x: e.clientX, y: e.clientY, moved: false }; if (n) n.held = true; canvas.setPointerCapture(e.pointerId); };
  canvas.onpointermove = (e) => {
    if (!drag) { const n = at(e); if (n !== hover) { hover = n; canvas.classList.toggle("over", !!n); kick(); } return; }
    const dx = e.clientX - drag.x, dy = e.clientY - drag.y; if (Math.hypot(dx, dy) < 3 && !drag.moved) return;
    drag.moved = touched = true; drag.x = e.clientX; drag.y = e.clientY;
    if (drag.n) { drag.n.x += dx / scale; drag.n.y += dy / scale; heat = Math.max(heat, 0.15); } else { ox += dx; oy += dy; }
    kick();
  };
  canvas.onpointerup = () => { if (!drag) return; const d = drag; drag = null; if (d.n) d.n.held = false; if (!d.moved) { picked = d.n; showCard(); } kick(); };
  canvas.onpointercancel = () => { if (drag && drag.n) drag.n.held = false; drag = null; };
  canvas.onwheel = (e) => { e.preventDefault(); touched = true; const r = canvas.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top, k = Math.exp(-e.deltaY * 0.0015), s = Math.min(5, Math.max(0.15, scale * k));
    ox = x - ((x - ox) / scale) * s; oy = y - ((y - oy) / scale) * s; scale = s; kick(); };
  function showCard() {
    card.hidden = !picked; if (!picked) return;
    const links = edges.filter((e) => e.a === picked || e.b === picked).map((e) => (e.a === picked ? e.b : e.a));
    card.replaceChildren(h("div", { class: "muted" }, picked.site ? `${links.length} pages from this site` : `${picked.kindTitle} · ${ago(picked.createdAt)}`), h("h3", {}, picked.title),
      links.length && !picked.site ? h("div", { class: "muted" }, "Connected to " + links.slice(0, 4).map((l) => l.title).join(", ") + (links.length > 4 ? ` and ${links.length - 4} more` : "")) : null,
      picked.site ? null : h("a", { href: "./#open=" + picked.id }, "Open in Composer"));
  }
  const ro = new ResizeObserver(() => { if (!touched) fit(); draw(); });
  ro.observe(canvas);
  if (mapFocus) { picked = byId.get(mapFocus) || null; mapFocus = null; showCard(); }
  stopView = () => { ro.disconnect(); if (frame) cancelAnimationFrame(frame); };
  kick();
}

// ---------- channels ----------
// One text per channel, prepared by CORTEX and shaped here. Sending happens in the CORTEX app, after approval.
let piece = localStorage.getItem("hub.piece");
async function channelsView(root) {
  const list = await get("records?kinds=manuscript&limit=100");
  if (!alive("channels")) return;
  if (!list.length) { root.replaceChildren(h("div", { class: "empty" }, h("h2", {}, "No writing yet"), h("p", {}, "Choose “Write on this” under a news item. The piece you write appears here, ready to be shaped for each channel."))); return; }
  if (!list.some((r) => r.id === piece)) piece = list[0].id;
  const right = h("div");
  const left = h("nav", { class: "pieces", "aria-label": "Your writing" });
  const drawLeft = () => left.replaceChildren(...list.map((r) => h("button", { class: r.id === piece ? "on" : "", onclick: act(async () => { piece = r.id; localStorage.setItem("hub.piece", piece); drawLeft(); await drawPiece(); }) }, h("span", { class: "n" }, r.title), h("span", { class: "muted" }, r.status))));
  const next = {
    Draft: "Shape the texts here. When the piece is done, send it to Review in Composer; approving and sending happen in CORTEX ▸ Publications.",
    Review: "In Review. Approve it in CORTEX ▸ Publications, where these texts are ready to send.",
    Revised: "Changed since it was published. Approve it again in CORTEX ▸ Publications to send these texts.",
  };
  async function drawPiece() {
    const id = piece;
    const [d, texts] = await Promise.all([get("records/" + id), get("news/channels/" + id)]);
    if (id !== piece || !alive("channels")) return;
    right.replaceChildren(h("h2", {}, d.record.title || "Untitled"),
      h("p", { class: "muted" }, next[d.record.status] || "Approved. Send these texts from CORTEX ▸ Publications."),
      h("p", {}, h("a", { href: "./#open=" + id }, "Edit the piece")), ...texts.map((c) => channelRow(c, id)));
  }
  drawLeft();
  root.replaceChildren(h("div", { class: "page" }, h("div", { class: "channels" }, left, right)));
  await drawPiece();
}
function channelRow(c, id) {
  const area = h("textarea", { rows: c.limit && c.limit < 600 ? 4 : 9, "aria-label": "Text for " + c.title, value: c.text });
  const count = h("span"), state = h("span", { class: "muted" });
  const keep = async (text) => (await put(`news/channels/${id}/${c.id}`, { text })).find((x) => x.id === c.id);
  const reset = h("button", { class: "link", onclick: act(async () => { c = await keep(""); area.value = c.text; state.textContent = ""; paint(); }) }, "Start over from the piece");
  const paint = () => { const n = [...area.value].length; count.textContent = c.limit ? `${n} of ${c.limit}` : `${n} characters`; count.className = "count " + (c.limit && n > c.limit ? "over" : "muted"); reset.hidden = !c.edited; };
  const save = debounce(async () => { try { c = await keep(area.value); state.textContent = "Saved"; paint(); } catch (e) { state.textContent = "Not saved: " + e.message; } }, 600);
  area.oninput = () => { state.textContent = ""; paint(); save(); };
  paint();
  return h("section", { class: "chan" }, h("h3", {}, c.title), area, h("div", { class: "acts" }, count, state, reset));
}

// ---------- sources ----------
async function sourcesView(root) {
  const [feeds, watches] = await Promise.all([get("news/feeds"), get("news").then((n) => n.watches)]);
  if (!alive("sources")) return;
  const topics = [...new Set([...TOPIC_ORDER, ...feeds.map((f) => f.topic)])].filter(Boolean);
  const again = () => sourcesView(root);
  const url = h("input", { type: "text", inputmode: "url", placeholder: "Site or feed address, e.g. simonwillison.net", "aria-label": "Site or feed address" });
  const topic = h("input", { type: "text", list: "topics", placeholder: "Topic", "aria-label": "Topic" });
  const go = h("button", { class: "primary" }, "Add source");
  const add = h("form", { class: "addfeed", onsubmit: act(async () => {
    if (!url.value.trim()) return;
    go.disabled = true; go.textContent = "Looking for its feed…";
    try {
      const { job } = await post("news/feeds", { url: url.value, topic: topic.value.trim() || "Other" });
      for (let n = 0; n < 60; n++) {
        await wait(700);
        const j = await get("news/feeds/jobs/" + job);
        if (j.state === "failed") throw new Error(j.error);
        if (j.state === "ok") { note("Added. Its news is in the stream."); await again(); return; }
      }
      throw new Error("The site did not answer in time.");
    } finally { go.disabled = false; go.textContent = "Add source"; }
  }) }, url, topic, h("datalist", { id: "topics" }, ...topics.map((t) => h("option", { value: t }))), go);
  const rows = feeds.map((f) => h("tr", { class: f.enabled ? "" : "off" },
    h("td", {}, h("input", { type: "checkbox", checked: f.enabled, "aria-label": "Follow " + f.title, onchange: act(async (e) => { await put("news/feeds/" + f.id, { enabled: e.target.checked }); await again(); }) })),
    h("td", {}, h("strong", {}, f.title), f.radarOnly ? h("span", { class: "muted" }, " for radars only") : null, f.lastError && f.enabled ? h("div", { class: "bad" }, f.lastError) : null),
    h("td", {}, h("input", { type: "text", list: "topics", value: f.topic, "aria-label": "Topic of " + f.title, onchange: act(async (e) => { await put("news/feeds/" + f.id, { topic: e.target.value.trim() }); note("Topic changed."); }) })),
    h("td", { class: "num" }, f.recent), h("td", { class: "wide muted" }, f.lastOK ? ago(f.lastOK) : "not yet")));
  const words = h("input", { type: "text", placeholder: "Words to watch, separated by commas", "aria-label": "Words to watch" }), name = h("input", { type: "text", placeholder: "Name (optional)", "aria-label": "Name of the watch" });
  root.replaceChildren(h("div", { class: "page" }, h("h2", {}, "Sources"), h("p", { class: "muted" }, "Paste any site: CORTEX looks for its feed, or reads its news page. Checked every half hour while CORTEX runs."), add,
    h("table", { class: "feeds" }, h("thead", {}, h("tr", {}, h("th", {}), h("th", {}, "Source"), h("th", {}, "Topic"), h("th", { class: "num" }, "This week"), h("th", { class: "wide" }, "Last read"))), h("tbody", {}, ...rows)),
    h("br"), h("h2", {}, "Watches"), h("p", { class: "muted" }, "A watch pulls everything that mentions your words, from all sources, into its own tab in News."),
    h("form", { class: "addfeed", onsubmit: act(async () => { await post("news/watches", { name: name.value.trim(), words: words.value }); await again(); }) }, words, name, h("button", { class: "primary" }, "Add watch")),
    h("div", { class: "watchlist" }, ...watches.map((w) => h("div", {}, h("strong", {}, w.name), h("span", { class: "muted" }, w.words), h("button", { class: "link", onclick: act(async () => { await post(`news/watches/${w.id}/remove`); await again(); }) }, "Remove"))))));
}

// ---------- the Ontology Explorer, beside the news ----------
// A separate app on this Mac, shown as it is. Nothing from CORTEX is sent to it, except an article's title and address when asked.
const EXPLORER = "http://127.0.0.1:8790"; // also in the page's security policy (ComposerAPI.swift)
let explorerWidth = Number(localStorage.getItem("hub.explorer")) || 0;
function sizeExplorer(px) {
  const max = Math.max(360, innerWidth - 380);
  explorerWidth = Math.round(Math.min(max, Math.max(360, px || innerWidth * 0.48)));
  document.body.style.setProperty("--side", explorerWidth + "px");
}
async function toggleExplorer(open = $("#explorer").hidden, path = "") {
  const box = $("#explorer"), b = $("#explorer-toggle");
  box.hidden = !open;
  b.setAttribute("aria-expanded", String(open));
  b.classList.toggle("primary", open);
  if (!open) { document.body.style.removeProperty("--side"); b.focus(); return; }
  sizeExplorer(explorerWidth);
  // Once loaded it stays as it was left, also when closed and opened again.
  const frame = $("iframe", box);
  if (!frame) await loadExplorer(path);
  else if (path) frame.src = EXPLORER + "/" + path;
}
/** Opens the Explorer's own page for linking an article. Only its title and address go along; choosing and saving happen there. */
let handing = null, handed = 0;
async function linkInExplorer(i) {
  const n = String(++handed);
  handing = { n, title: i.title, ready: false };
  await toggleExplorer(true, "#/link-article?" + new URLSearchParams({ title: i.title, url: i.url, from: location.origin, n }));
  if (!$("#explorer iframe")) return; // not running; the sidebar says so
  await wait(6000);
  if (handing && handing.n === n && !handing.ready && !$("#explorer").hidden) note("This version of the Ontology Explorer cannot take articles yet. It needs an update.", true);
}
window.addEventListener("message", (e) => {
  const frame = $("#explorer iframe"), m = e.data;
  if (e.origin !== EXPLORER || !frame || e.source !== frame.contentWindow || !m || !handing || m.n !== handing.n) return;
  if (m.type === "explorer:link-ready") handing.ready = true;
  if (m.type === "explorer:linked") { handing.ready = true; note(`“${handing.title}” is linked to ${String(m.concept || "the concept").slice(0, 120)} in the Ontology Explorer.`); }
});
async function loadExplorer(path = "") {
  const box = $("#explorer");
  const grip = h("div", { class: "grip", role: "separator", tabindex: "0", "aria-orientation": "vertical", "aria-label": "Width of the Ontology Explorer" });
  grip.onpointerdown = (e) => { grip.setPointerCapture(e.pointerId); box.classList.add("resizing"); };
  grip.onpointermove = (e) => { if (box.classList.contains("resizing")) sizeExplorer(innerWidth - e.clientX); };
  grip.onpointerup = grip.onpointercancel = () => { box.classList.remove("resizing"); localStorage.setItem("hub.explorer", explorerWidth); };
  grip.onkeydown = (e) => { const d = { ArrowLeft: 40, ArrowRight: -40 }[e.key]; if (d) { e.preventDefault(); sizeExplorer(explorerWidth + d); localStorage.setItem("hub.explorer", explorerWidth); } };
  const top = h("div", { class: "top" }, h("strong", {}, "Ontology Explorer"), h("a", { class: "button", href: EXPLORER, target: "_blank", rel: "noopener noreferrer" }, "Open in its own tab"), h("button", { onclick: () => toggleExplorer(false) }, "Close"));
  // A frame cannot tell that nothing answered, so that is asked first.
  const up = await fetch(EXPLORER, { mode: "no-cors", cache: "no-store" }).then(() => true, () => false);
  box.replaceChildren(grip, top, up ? h("iframe", { src: EXPLORER + "/" + path, title: "Ontology Explorer" })
    : h("div", { class: "empty" }, h("h2", {}, "The Explorer is not running"), h("p", {}, "Start it on this Mac with scripts/explorer start in its folder, then try again."), h("button", { onclick: act(() => loadExplorer(path)) }, "Try again")));
}

// ---------- start ----------
document.addEventListener("DOMContentLoaded", () => {
  if (!token()) { $("#pairing").hidden = false; return; }
  $("#add").onsubmit = act(async () => {
    const box = $("#add-url"), url = box.value.trim();
    if (!url) return;
    const r = await post("news/items", { url });
    box.value = "";
    await openItem(r.item);
    // The page's own title is known once it has been read.
    const full = await get("news/items/" + r.item.id);
    if (reading === r.item.id && full.item.title !== r.item.title) openItem(full.item);
  });
  $("#explorer-toggle").onclick = act(() => toggleExplorer());
  window.addEventListener("resize", () => { if (!$("#explorer").hidden) sizeExplorer(explorerWidth); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape" && !$("#reader").hidden && !$("dialog[open]")) closeReader(); });
  window.addEventListener("hashchange", () => { const v = location.hash.slice(1).split("&")[0]; if (v !== view) show(v); });
  // hub.html#channels&piece=<id>: from the app's Publications screen.
  const [first, ...rest] = location.hash.slice(1).split("&");
  const asked = new URLSearchParams(rest.join("&")).get("piece");
  if (asked) { piece = asked; localStorage.setItem("hub.piece", asked); }
  show(first || "news");
});
