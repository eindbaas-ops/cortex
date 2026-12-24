// Renders Mermaid text with the bundled Mermaid library: on this machine, nothing is sent anywhere.
import React, { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { download, ErrorBox, isTyping, Kbd, Loading } from "./util";

type Drawn = { code: string; svg: string; w: number; h: number };
let seq = 0;
async function draw(code: string): Promise<Drawn> {
  const { default: mermaid } = await import("mermaid"); // its own chunk: loaded when a diagram is first shown
  mermaid.initialize({ startOnLoad: false, securityLevel: "strict", theme: "base", maxEdges: 5000, maxTextSize: 2_000_000,
    flowchart: { nodeSpacing: 18, rankSpacing: 50, wrappingWidth: 320, padding: 8 } });
  const r = await mermaid.render(`mermaid-${++seq}`, code);
  return { code, svg: r.svg, w: r.width, h: r.height };
}

const clamp = (z: number) => Math.min(3, Math.max(0.05, z));

export function MermaidDiagram({ code, name, tools, selected, onPick }: {
  code: string; name: string; tools?: React.ReactNode;
  selected?: string | null; // Mermaid id of the node or edge to highlight
  onPick?: (id: string | null) => void;
}) {
  const [drawn, setDrawn] = useState<Drawn | null>(null);
  const [error, setError] = useState<any>(null);
  const [zoom, setZoom] = useState(1);
  const [showText, setShowText] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  const art = useRef<HTMLDivElement>(null);
  const anchor = useRef<{ fx: number; fy: number; px: number; py: number } | null>(null);
  const drag = useRef<{ x: number; y: number; left: number; top: number; moved: boolean } | null>(null);

  useEffect(() => {
    let live = true;
    draw(code).then((d) => { if (live) { setDrawn(d); setError(null); } }, (e) => { if (live) setError(e); });
    return () => { live = false; };
  }, [code]);

  const fit = useCallback((min = 0) => {
    const el = box.current;
    if (el && drawn) setZoom(clamp(Math.max(min, Math.min(1, (el.clientWidth - 32) / drawn.w, (el.clientHeight - 32) / drawn.h))));
  }, [drawn]);
  // Open at a size that can be read, even when the whole drawing does not fit. A redraw of the same size keeps the zoom.
  const size = useRef("");
  useLayoutEffect(() => {
    const s = drawn ? `${drawn.w}x${drawn.h}` : "";
    if (s !== size.current) { size.current = s; fit(0.6); }
  }, [drawn, fit]);

  // zoom around a point: keep what is under it in place
  const zoomTo = useCallback((next: number, px?: number, py?: number) => {
    const el = box.current, a = art.current;
    if (!el || !a) return;
    const x = px ?? el.clientWidth / 2, y = py ?? el.clientHeight / 2;
    const b = el.getBoundingClientRect(), r = a.getBoundingClientRect();
    anchor.current = { fx: (b.left + x - r.left) / r.width, fy: (b.top + y - r.top) / r.height, px: x, py: y };
    setZoom(clamp(next));
  }, []);
  useLayoutEffect(() => {
    const el = box.current, a = art.current, k = anchor.current;
    anchor.current = null;
    if (!el || !a || !k) return;
    const b = el.getBoundingClientRect(), r = a.getBoundingClientRect();
    el.scrollLeft += r.left + k.fx * r.width - (b.left + k.px);
    el.scrollTop += r.top + k.fy * r.height - (b.top + k.py);
  }, [zoom]);

  useEffect(() => {
    const el = box.current;
    if (!el) return;
    const wheel = (e: WheelEvent) => { // pinch, or ⌘/ctrl and scroll; a plain scroll moves the page of the diagram
      if (!e.ctrlKey && !e.metaKey) return;
      e.preventDefault();
      const b = el.getBoundingClientRect();
      zoomTo(zoom * Math.exp(-e.deltaY * 0.01), e.clientX - b.left, e.clientY - b.top);
    };
    el.addEventListener("wheel", wheel, { passive: false });
    return () => el.removeEventListener("wheel", wheel);
  }, [zoom, zoomTo, showText, drawn]);

  useEffect(() => {
    const f = (e: KeyboardEvent) => { if (e.key === "f" && !isTyping(e) && !e.metaKey && !e.ctrlKey && !e.altKey) fit(); };
    window.addEventListener("keydown", f);
    return () => window.removeEventListener("keydown", f);
  }, [fit]);

  // nodes that can be picked are reachable by keyboard too
  useEffect(() => {
    if (!onPick) return;
    art.current?.querySelectorAll(".nodes [data-id]").forEach((n) => { n.setAttribute("tabindex", "0"); n.setAttribute("role", "button"); });
  }, [drawn, onPick, showText]);
  useEffect(() => {
    art.current?.querySelectorAll("[data-id]").forEach((n) => n.classList.toggle("mm-selected", !!selected && n.getAttribute("data-id") === selected));
    const n = art.current?.querySelector(".mm-selected"), el = box.current;
    if (!n || !el) return;
    const r = n.getBoundingClientRect(), b = el.getBoundingClientRect(); // chosen elsewhere, such as search: bring it into view
    if (r.right < b.left + 20 || r.left > b.right - 20 || r.bottom < b.top + 20 || r.top > b.bottom - 20) n.scrollIntoView({ block: "center", inline: "center" });
  }, [drawn, selected, showText]);

  const idAt = (t: EventTarget) => (t as Element).closest?.("[data-id]")?.getAttribute("data-id") || null;

  return (
    <div className="mermaid-view">
      <div className="toolbar" role="toolbar" aria-label="Mermaid tools">
        {tools}
        <div className="tb-group right">
          {!showText && <>
            <button className="btn btn-sm" onClick={() => zoomTo(zoom / 1.25)} aria-label="Zoom out">−</button>
            <span className="muted small mm-zoom">{Math.round(zoom * 100)}%</span>
            <button className="btn btn-sm" onClick={() => zoomTo(zoom * 1.25)} aria-label="Zoom in">＋</button>
            <button className="btn btn-sm" onClick={() => fit()} title="Fit (F)">Fit <Kbd>F</Kbd></button>
          </>}
          <button className={`btn btn-sm ${showText ? "on" : ""}`} aria-pressed={showText} onClick={() => setShowText(!showText)}>Text</button>
          {showText && <button className="btn btn-sm" onClick={() => navigator.clipboard?.writeText(code)}>Copy</button>}
          <button className="btn btn-sm" onClick={() => download(`${name}.mmd`, code, "text/plain")}>Download .mmd</button>
          <button className="btn btn-sm" disabled={!drawn} onClick={() => drawn && download(`${name}.svg`, drawn.svg, "image/svg+xml")}>Download SVG</button>
        </div>
      </div>
      {error && <div className="pad"><ErrorBox error={{ message: `Mermaid could not draw this: ${error.message || error}` }} /></div>}
      {showText ? <pre className="code mm-text">{code}</pre> : !drawn ? !error && <Loading label="Drawing" /> : !error && (
        <div className="mm-scroll" ref={box}
          onPointerDown={(e) => { if (e.button === 0 && e.pointerType === "mouse") drag.current = { x: e.clientX, y: e.clientY, left: box.current!.scrollLeft, top: box.current!.scrollTop, moved: false }; }}
          onPointerMove={(e) => {
            const d = drag.current;
            if (!d) return;
            if (!(e.buttons & 1)) { drag.current = null; return; }
            if (Math.abs(e.clientX - d.x) + Math.abs(e.clientY - d.y) > 4) d.moved = true;
            if (d.moved) { box.current!.scrollLeft = d.left - (e.clientX - d.x); box.current!.scrollTop = d.top - (e.clientY - d.y); }
          }}
          onClick={(e) => { const moved = drag.current?.moved; drag.current = null; if (!moved) onPick?.(idAt(e.target)); }}
          onKeyDown={(e) => { const id = idAt(e.target); if (id && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); onPick?.(id); } }}>
          <div className={`mm-art ${onPick ? "pickable" : ""}`} ref={art} style={{ width: drawn.w * zoom, height: drawn.h * zoom }} dangerouslySetInnerHTML={{ __html: drawn.svg }} />
        </div>
      )}
    </div>
  );
}
