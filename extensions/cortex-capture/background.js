// CORTEX Capture: opens the local Composer with the page as context. Nothing is sent anywhere else:
// the page address, title and selected text travel only in the URL fragment of a 127.0.0.1 tab,
// which the browser never sends to a server. Composer itself decides what to save, after you edit.
const DEFAULT_BASE = "http://127.0.0.1:4310";

async function base() {
  const { composerBase } = await chrome.storage.sync.get("composerBase");
  return (composerBase || DEFAULT_BASE).replace(/\/+$/, "");
}

async function selectionIn(tab) {
  try {
    const [r] = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: () => String(getSelection() || "") });
    return (r && r.result) || "";
  } catch (_) {
    return ""; // pages the browser protects (settings, the web store) cannot be read
  }
}

async function open(mode, { url, title, text }) {
  const p = new URLSearchParams({ mode });
  if (url) p.set("url", url);
  if (title) p.set("title", title);
  if (text) p.set("text", text.slice(0, 6000));
  chrome.tabs.create({ url: `${await base()}/composer/#${p.toString()}` });
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({ id: "source", title: "Capture page as source in CORTEX", contexts: ["page", "link"] });
  chrome.contextMenus.create({ id: "quote", title: "Capture selection in CORTEX", contexts: ["selection"] });
});

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId === "quote") {
    open("source", { url: tab.url, title: tab.title, text: info.selectionText });
  } else if (info.linkUrl) {
    open("source", { url: info.linkUrl, title: "" });
  } else {
    open("source", { url: tab.url, title: tab.title });
  }
});

chrome.action.onClicked.addListener(async (tab) => {
  open("source", { url: tab.url, title: tab.title, text: await selectionIn(tab) });
});
