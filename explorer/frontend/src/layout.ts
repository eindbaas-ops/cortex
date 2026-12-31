// Automatic layout: layered inside each cluster (a group, or a broader concept with what is under it), clusters packed side by side
// so a map with many flows still fits one screen. Deterministic: the same model always gets the same picture.
import type { St } from "./ModelCanvas";

type XY = { x: number; y: number };
const W = 200, GX = 40, GY = 54, PAD = 24, HEAD = 34;
export const nodeHeight = (n: any) => { const c = n.attrs?.columns?.length || 0; return 52 + Math.ceil(Math.max(0, String(n.label).length - 26) / 26) * 16 + (c ? 10 + Math.min(c, 9) * 16 : 0); };

export function autoLayout(st: St, dir: "TB" | "LR" = "TB"): Record<string, XY> {
  const nodes = new Map(st.nodes.map((n) => [n.id, n]));
  // "broader" points from the narrower to the broader term; people read it top-down
  const links = st.edges.filter((e) => e.source !== e.target && nodes.has(e.source) && nodes.has(e.target)).map((e) => (e.kind === "broader" ? [e.target, e.source] : [e.source, e.target]) as [string, string]);
  const parent = new Map<string, string>();
  st.edges.forEach((e) => { if (e.kind === "broader" && !parent.has(e.source)) parent.set(e.source, e.target); });
  const root = (id: string) => { const seen = new Set<string>(); while (parent.has(id) && !seen.has(id)) { seen.add(id); id = parent.get(id)!; } return id; };
  const grouped = new Set(st.nodes.map((n) => n.group).filter(Boolean)).size > 1;
  const keyOf = (n: any) => (grouped ? n.group || "" : parent.size ? root(n.id) : "");
  const clusters = new Map<string, string[]>();
  st.nodes.forEach((n) => { const k = keyOf(n); clusters.set(k, [...(clusters.get(k) || []), n.id]); });

  const blocks = [...clusters.values()].map((ids) => inner(ids, links, nodes, dir, clusters.size > 1 ? 3 : 6));
  const pos: Record<string, XY> = {};
  const area = blocks.reduce((a, b) => a + (b.w + 2 * PAD + GX) * (b.h + 2 * PAD + HEAD + GY), 0);
  const limit = Math.max(Math.sqrt(area) * 1.45, ...blocks.map((b) => b.w + 2 * PAD));
  let x = 0, y = 0, tall = 0;
  blocks.forEach((b) => {
    if (x > 0 && x + b.w + 2 * PAD > limit) { x = 0; y += tall + GY; tall = 0; }
    Object.entries(b.pos).forEach(([id, p]) => { pos[id] = { x: x + PAD + p.x, y: y + PAD + HEAD + p.y }; });
    x += b.w + 2 * PAD + GX; tall = Math.max(tall, b.h + 2 * PAD + HEAD);
  });
  return pos;
}

function inner(ids: string[], all: [string, string][], nodes: Map<string, any>, dir: "TB" | "LR", perRow: number) {
  const own = new Set(ids);
  const links = all.filter(([a, b]) => own.has(a) && own.has(b));
  const out = new Map<string, string[]>(ids.map((i) => [i, []])), into = new Map<string, string[]>(ids.map((i) => [i, []]));
  links.forEach(([a, b]) => { out.get(a)!.push(b); into.get(b)!.push(a); });
  const left = new Map(ids.map((i) => [i, into.get(i)!.length]));
  const layer = new Map<string, number>();
  const placed = new Set<string>();
  // longest path; a cycle is opened at the first of its nodes in reading order
  while (placed.size < ids.length) {
    const free = ids.filter((i) => !placed.has(i) && left.get(i)! <= 0);
    const now = free.length ? free : [ids.find((i) => !placed.has(i) && layer.has(i)) || ids.find((i) => !placed.has(i))!];
    now.forEach((i) => { placed.add(i); if (!layer.has(i)) layer.set(i, 0); out.get(i)!.forEach((m) => { left.set(m, left.get(m)! - 1); if (!placed.has(m)) layer.set(m, Math.max(layer.get(m) ?? 0, layer.get(i)! + 1)); }); });
  }
  const loose = ids.filter((i) => !out.get(i)!.length && !into.get(i)!.length);
  const rows: string[][] = [];
  ids.forEach((i) => { if (!loose.includes(i)) (rows[layer.get(i)!] ||= []).push(i); });
  const lines: string[][] = [];
  const at = new Map<string, number>();
  const chunk = (r: string[]) => { for (let i = 0; i < r.length; i += perRow) lines.push(r.slice(i, i + perRow)); };
  rows.filter(Boolean).forEach((r) => {
    const mid = (i: string) => { const p = into.get(i)!.filter((q) => at.has(q)); return p.length ? p.reduce((s, q) => s + at.get(q)!, 0) / p.length : 1e6; };
    const sorted = r.map((i, k) => [i, mid(i), k] as [string, number, number]).sort((a, b) => a[1] - b[1] || a[2] - b[2]).map(([i]) => i);
    sorted.forEach((i, k) => at.set(i, k - (sorted.length - 1) / 2));
    chunk(sorted);
  });
  chunk(loose);
  const pos: Record<string, XY> = {};
  const step = W + GX;
  if (dir === "LR") {
    const H = Math.max(...ids.map((i) => nodeHeight(nodes.get(i)))) + 30, most = Math.max(...lines.map((l) => l.length));
    lines.forEach((l, a) => l.forEach((i, k) => { pos[i] = { x: a * (W + 90), y: (k + (most - l.length) / 2) * H }; }));
    return { pos, w: lines.length * (W + 90) - 90, h: most * H - 30 };
  }
  const w = Math.max(...lines.map((l) => l.length)) * step - GX;
  let y = 0;
  lines.forEach((l) => {
    const off = (w - (l.length * step - GX)) / 2;
    l.forEach((i, k) => { pos[i] = { x: off + k * step, y }; });
    y += Math.max(...l.map((i) => nodeHeight(nodes.get(i)))) + GY;
  });
  return { pos, w, h: y - GY };
}

/** One background box per group, sized to its members. */
export function groupBoxes(st: St, pos: Record<string, XY>) {
  if ((st.groups || []).length < 1) return [];
  return st.groups.map((g) => {
    const m = st.nodes.filter((n) => n.group === g.id && pos[n.id]);
    if (!m.length) return null;
    const x = Math.min(...m.map((n) => pos[n.id].x)) - PAD, y = Math.min(...m.map((n) => pos[n.id].y)) - PAD - HEAD + 8;
    return { id: `group:${g.id}`, type: "g", position: { x, y }, data: { label: g.label }, draggable: false, selectable: false, connectable: false, focusable: false, zIndex: -1,
      style: { width: Math.max(...m.map((n) => pos[n.id].x + W)) - x + PAD, height: Math.max(...m.map((n) => pos[n.id].y + nodeHeight(n))) - y + PAD, pointerEvents: "none" as const } };
  }).filter(Boolean) as any[];
}

/** When every connection says the same, say it once above the diagram instead of on every line. */
export function commonLabel(st: St): string | null {
  const l = new Set(st.edges.map((e) => e.label));
  return st.edges.length > 3 && l.size === 1 ? [...l][0] || null : null;
}
