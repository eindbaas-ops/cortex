// Project map as Mermaid text. Pure: the same objects and links always give the same text, so it can be pasted elsewhere.
import type { Link, LinkType, Obj, ObjectType } from "./api";

export type MermaidMap = { code: string; objectOf: Record<string, string>; linkOf: Record<string, string>; edgeCount: number };

const FAMILY_STYLE: Record<string, string> = {
  business: "fill:#fdf3e0,stroke:#b7791f", engineering: "fill:#eaefff,stroke:#3b5bdb", data: "fill:#e2f4f2,stroke:#0f8a7e",
  research: "fill:#f3ecfb,stroke:#7c4dbe", automation: "fill:#eef0f2,stroke:#5c6672", knowledge: "fill:#f3ecfb,stroke:#7c4dbe",
  modeling: "fill:#eef0f2,stroke:#5c6672",
};
// Mermaid shape per object type; everything else is a rectangle.
const SHAPE: Record<string, [string, string]> = {
  decision: ["{{", "}}"], concept: ["(", ")"], process: ["([", "])"], db_table: ["[(", ")]"], question: [">", "]"],
};

// Titles are free text. Everything Mermaid could read as syntax or markup becomes a character code.
export const mermaidText = (s: string) => s.replace(/\s+/g, " ").trim().replace(/[#&<>"`\\*_[\]{}|]/g, (c) => `#${c.charCodeAt(0)};`);
const clip = (s: string, n: number) => (s.length > n ? s.slice(0, n - 1).trimEnd() + "…" : s);

export function mapToMermaid(objects: Obj[], links: Link[], opts: {
  direction: "LR" | "TB"; labels: boolean; typeOf: (k: string) => ObjectType | undefined; linkTypes: LinkType[];
}): MermaidMap {
  const nodeId = new Map(objects.map((o, i) => [o.id, `n${i}`]));
  const objectOf: Record<string, string> = {}, linkOf: Record<string, string> = {};
  const lines = [`flowchart ${opts.direction}`];
  const families = new Set<string>();
  objects.forEach((o) => {
    const id = nodeId.get(o.id)!;
    const family = opts.typeOf(o.type_key)?.family || "engineering";
    const [open, close] = SHAPE[o.type_key] || ["[", "]"];
    families.add(family);
    objectOf[id] = o.id;
    lines.push(`  ${id}${open}"${mermaidText(o.stable_id)} · ${mermaidText(clip(o.title, 90))}"${close}:::${family}`);
  });
  const pairs = new Map<string, number>();
  let edgeCount = 0;
  links.forEach((l) => {
    let a = nodeId.get(l.source_id), b = nodeId.get(l.target_id);
    if (!a || !b) return;
    const lt = opts.linkTypes.find((t) => t.key === l.type_key);
    let label = l.label || lt?.label || l.type_key;
    // A hierarchy reads from the broad concept to the narrow one, so the parent comes first in the layout.
    if (l.type_key === "broader") { [a, b] = [b, a]; label = l.inverse_label || lt?.inverse_label || label; }
    // A relation that reads the same both ways has no arrowhead. Dashed means inferred, as on the canvas.
    const both = !!lt && lt.label === lt.inverse_label;
    const line = l.confidence === "inferred" ? (both ? "-.-" : "-.->") : (both ? "---" : "-->");
    const k = pairs.get(`${a}_${b}`) || 0;
    pairs.set(`${a}_${b}`, k + 1);
    linkOf[`L_${a}_${b}_${k}`] = l.id; // Mermaid's own edge id
    edgeCount++;
    lines.push(`  ${a} ${line}${opts.labels ? `|"${mermaidText(label)}"|` : ""} ${b}`);
  });
  [...families].sort().forEach((f) => lines.push(`  classDef ${f} ${FAMILY_STYLE[f] || FAMILY_STYLE.engineering},color:#1b1d21`));
  return { code: lines.join("\n") + "\n", objectOf, linkOf, edgeCount };
}
