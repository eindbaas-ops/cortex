// Typed client for the Explorer API. All calls carry the acting user; the server enforces access.

export type Obj = {
  id: string; workspace_id: string; project_id: string; type_key: string; stable_id: string; title: string;
  status: string; design_state: string; visibility: string; owner_label: string; attributes: Record<string, any>;
  revision_no: number; lock_version: number; is_example: boolean; retired_at: string | null; created_at: string;
  updated_at: string; updated_by: string | null; x?: number | null; y?: number | null; pinned?: boolean | null;
};
export type Link = {
  id: string; type_key: string; source_id: string; target_id: string; confidence: "confirmed" | "inferred";
  rationale: string; evidence_note: string; revision_no: number; lock_version: number; label?: string; inverse_label?: string;
  warnings?: { code: string; message: string }[];
};
export type DetailLink = {
  id: string; type_key: string; confidence: string; rationale: string; direction: "in" | "out"; label: string;
  other_id: string; other_stable_id: string; other_title: string; other_type: string; lock_version: number;
};
export type ObjDetail = Obj & {
  links: DetailLink[];
  revisions: { revision_no: number; title: string; status: string; attributes: Record<string, any>; reason: string; created_at: string; actor: string }[];
  source_refs: { system: string; workspace: string; external_id: string; version: string; url: string; note: string }[];
  baselines: { id: string; version_no: number; label: string; revision_no: number; feature_stable_id: string }[];
  evidence: any[];
};
export type ObjectType = { key: string; family: string; label: string; id_prefix: string; fields: string[]; properties: Record<string, any> };
export type LinkType = { key: string; label: string; inverse_label: string; description: string; source_types: string[]; target_types: string[]; acyclic: boolean };
export type Registry = { object_types: ObjectType[]; link_types: LinkType[] };
export type Project = {
  id: string; workspace_id: string; key: string; name: string; purpose: string; next_decision: string;
  workspace_name: string; workspace_slug: string; workspace_kind: string; workspace_is_example: boolean; role: string;
};
export type Graph = { project: Project; objects: Obj[]; links: Link[]; cycles: string[][] };

export class ApiError extends Error {
  constructor(public status: number, public code: string, message: string, public detail?: any) { super(message); }
}

let actor = localStorage.getItem("explorer.actor") || "";
export const getActor = () => actor;
export function setActor(h: string) { actor = h; localStorage.setItem("explorer.actor", h); }

async function call<T>(method: string, path: string, body?: any): Promise<T> {
  const headers: Record<string, string> = {};
  if (actor) headers["X-Explorer-Actor"] = actor;
  if (body !== undefined) headers["Content-Type"] = "application/json";
  let res: Response;
  try {
    res = await fetch(path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  } catch {
    throw new ApiError(0, "network", "The Explorer server is not reachable. Is it running? (scripts/explorer start)");
  }
  const text = await res.text();
  const data = text ? (() => { try { return JSON.parse(text); } catch { return text; } })() : null;
  if (!res.ok) {
    const e = data?.error;
    throw new ApiError(res.status, e?.code || "error", e?.message || `Request failed (${res.status})`, e?.detail);
  }
  return data as T;
}

export const api = {
  get: <T,>(p: string) => call<T>("GET", p),
  post: <T,>(p: string, b?: any) => call<T>("POST", p, b ?? {}),
  put: <T,>(p: string, b: any) => call<T>("PUT", p, b),
  patch: <T,>(p: string, b: any) => call<T>("PATCH", p, b),
  del: <T,>(p: string) => call<T>("DELETE", p),
  text: async (p: string) => {
    const r = await fetch(p, { headers: actor ? { "X-Explorer-Actor": actor } : {} });
    if (!r.ok) throw new ApiError(r.status, "error", "Download failed");
    return r.text();
  },
};
