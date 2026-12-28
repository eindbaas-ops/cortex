// Pieces: Composer's own page for what goes on Convergency, shown inside the Explorer.
// The text stays in Composer and on the desk. The Explorer cannot read it through this frame, and stores nothing.
import React, { useCallback, useEffect, useState } from "react";
import { Empty, Loading, useApp } from "./util";

export function PiecesPage() {
  const { session } = useApp();
  const page = `${session.composer}/composer/pieces.html`;
  const [state, setState] = useState<"asking" | "up" | "down">("asking");
  const look = useCallback(() => {
    setState("asking");
    // Composer does not answer other addresses, so this only tells whether something is there.
    fetch(`${session.composer}/api/v1/health`, { mode: "no-cors", cache: "no-store" }).then(() => setState("up"), () => setState("down"));
  }, [session.composer]);
  useEffect(look, [look]);
  useEffect(() => {
    const c = document.getElementById("crumbs");
    if (c) c.textContent = "Pieces";
    return () => { if (c) c.textContent = ""; };
  }, []);
  // The browser keeps the pairing with Composer per address name, so "localhost" would look unpaired.
  if (location.hostname !== new URL(page).hostname) {
    const here = new URL(location.href);
    here.hostname = new URL(page).hostname;
    return <div className="page"><Empty title="Open the Explorer at its usual address"><a className="btn" href={here.href}>Go to {here.host}</a></Empty></div>;
  }
  if (state === "asking") return <Loading label="Opening your pieces" />;
  if (state === "down") return <div className="page"><Empty title="CORTEX is not running">Open CORTEX on this Mac; your pieces are edited there. <button className="btn btn-sm" onClick={look}>Try again</button></Empty></div>;
  return <iframe className="pieces-frame" src={page} title="Your pieces, in Composer" allow="clipboard-write" />;
}
