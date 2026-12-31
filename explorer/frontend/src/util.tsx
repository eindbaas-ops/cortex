import React, { createContext, useCallback, useContext, useEffect, useState } from "react";
import type { ObjectType, Registry } from "./api";

// ---------------------------------------------------------------- routing (hash deep links)

export type Route =
  | { page: "home" }
  | { page: "library" }
  | { page: "writing" }
  | { page: "law"; params: URLSearchParams }
  | { page: "pieces" }
  | { page: "link-article"; params: URLSearchParams }
  | { page: "project"; projectId: string; view: string; params: URLSearchParams };

export function parseRoute(hash: string): Route {
  const h = hash.replace(/^#\/?/, "");
  const [path, qs] = h.split("?");
  const parts = path.split("/").filter(Boolean);
  if (parts[0] === "library") return { page: "library" };
  if (parts[0] === "law") return { page: "law", params: new URLSearchParams(qs || "") };
  if (parts[0] === "writing") return { page: "writing" };
  if (parts[0] === "pieces") return { page: "pieces" };
  if (parts[0] === "link-article") return { page: "link-article", params: new URLSearchParams(qs || "") };
  if (parts[0] === "p" && parts[1]) {
    return { page: "project", projectId: parts[1], view: parts[2] || "", params: new URLSearchParams(qs || "") };
  }
  return { page: "home" };
}

export function href(projectId: string, view: string, params: Record<string, string | undefined | null> = {}) {
  const q = new URLSearchParams();
  Object.entries(params).forEach(([k, v]) => v && q.set(k, v));
  const s = q.toString();
  return `#/p/${projectId}/${view}${s ? "?" + s : ""}`;
}

export function navigate(to: string, replace = false) {
  if (replace) history.replaceState(null, "", to);
  else history.pushState(null, "", to);
  window.dispatchEvent(new HashChangeEvent("hashchange"));
}

export function useRoute(): Route {
  const [r, setR] = useState(() => parseRoute(location.hash));
  useEffect(() => {
    const f = () => setR(parseRoute(location.hash));
    window.addEventListener("hashchange", f);
    window.addEventListener("popstate", f);
    return () => { window.removeEventListener("hashchange", f); window.removeEventListener("popstate", f); };
  }, []);
  return r;
}

// ---------------------------------------------------------------- app context

export type SessionUser = { handle: string; display_name: string; kind?: string; simulated?: boolean; role_label?: string };
export type Session = { actor: { handle: string; display_name: string }; users: SessionUser[];
  product_name: string; integrations: { key: string; label: string; state: string; enabled: boolean; note: string }[];
  owner?: string | null; practising?: boolean; writing?: boolean; composer?: string | null; llm?: { provider: string; model: string | null; billing: string | null; how_to_change: string }; embed_model?: string | null };

type Toast = { id: number; kind: "ok" | "error" | "warn"; text: string };
type Ctx = { registry: Registry; session: Session; toast: (text: string, kind?: Toast["kind"]) => void;
  typeOf: (k: string) => ObjectType | undefined; reloadSession: () => void };
export const AppCtx = createContext<Ctx>(null as any);
export const useApp = () => useContext(AppCtx);

export function useToasts() {
  const [toasts, setToasts] = useState<Toast[]>([]);
  const toast = useCallback((text: string, kind: Toast["kind"] = "ok") => {
    const id = Date.now() + Math.random();
    setToasts((t) => [...t.slice(-3), { id, kind, text }]);
    setTimeout(() => setToasts((t) => t.filter((x) => x.id !== id)), kind === "error" ? 7000 : 3500);
  }, []);
  const view = (
    <div className="toasts" role="status" aria-live="polite">
      {toasts.map((t) => <div key={t.id} className={`toast toast-${t.kind}`}>{t.text}</div>)}
    </div>
  );
  return { toast, view };
}

// ---------------------------------------------------------------- small components

export const FAMILY_GLYPH: Record<string, string> = { business: "◆", engineering: "■", data: "▤", research: "●", automation: "▲", knowledge: "✦", modeling: "◇" };

export function TypeTag({ type, compact }: { type: string; compact?: boolean }) {
  const { typeOf } = useApp();
  const t = typeOf(type);
  return (
    <span className={`type-tag fam-${t?.family || "engineering"}`} title={t?.label}>
      <span className="glyph">{FAMILY_GLYPH[t?.family || "engineering"]}</span>{!compact && (t?.label || type)}
    </span>
  );
}

export function Status({ s }: { s: string }) {
  return <span className={`status status-${s}`}>{s}</span>;
}

export function Id({ children }: { children: React.ReactNode }) {
  return <code className="sid">{children}</code>;
}

export function Kbd({ children }: { children: React.ReactNode }) {
  return <kbd>{children}</kbd>;
}

export function Empty({ title, children }: { title: string; children?: React.ReactNode }) {
  return <div className="empty"><div className="empty-title">{title}</div>{children && <div className="empty-body">{children}</div>}</div>;
}

export function Loading({ label = "Loading" }: { label?: string }) {
  return <div className="loading" aria-busy="true"><span className="spinner" />{label}…</div>;
}

export function ErrorBox({ error, onRetry }: { error: any; onRetry?: () => void }) {
  const denied = error?.code === "access_denied";
  return (
    <div className={`errorbox ${denied ? "denied" : ""}`} role="alert">
      <div className="errorbox-title">{denied ? "Access denied" : error?.status === 0 ? "Server not reachable" : "Something went wrong"}</div>
      <div>{error?.message || String(error)}</div>
      {error?.detail?.errors && <ul>{error.detail.errors.map((e: string, i: number) => <li key={i}>{e}</li>)}</ul>}
      {error?.detail?.problems && <ul>{error.detail.problems.map((e: string, i: number) => <li key={i}>{e}</li>)}</ul>}
      {onRetry && <button className="btn" onClick={onRetry}>Try again</button>}
    </div>
  );
}

export function useAsync<T>(fn: () => Promise<T>, deps: any[]) {
  const [state, set] = useState<{ data?: T; error?: any; loading: boolean }>({ loading: true });
  const [tick, setTick] = useState(0);
  useEffect(() => {
    let live = true;
    set((s) => ({ ...s, loading: true, error: undefined }));
    fn().then((data) => live && set({ data, loading: false }), (error) => live && set({ error, loading: false }));
    return () => { live = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [...deps, tick]);
  return { ...state, reload: () => setTick((t) => t + 1) };
}

export function ago(iso?: string | null) {
  if (!iso) return "never";
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  return new Date(iso).toLocaleDateString(undefined, { day: "numeric", month: "short" });
}

export function download(name: string, text: string, mime: string) {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([text], { type: mime }));
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

export const isTyping = (e: KeyboardEvent) => {
  const t = e.target as HTMLElement;
  return t && (t.tagName === "INPUT" || t.tagName === "TEXTAREA" || t.tagName === "SELECT" || t.isContentEditable);
};
