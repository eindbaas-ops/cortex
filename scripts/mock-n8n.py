#!/usr/bin/env python3
"""A stand-in for the n8n webhook, so the CORTEX → n8n → journal flow can be tried locally.

    python3 scripts/mock-n8n.py --token test-token [--port 5678] [--fail-first 2] [--out /tmp/journal]

Then in CORTEX ▸ Publishing Settings: mode Live, URL http://localhost:5678/webhook/cortex,
credential `test-token`. The mock:
  * rejects requests without `Authorization: Bearer <token>` (401),
  * answers the first N requests with 503 to exercise CORTEX's retries (--fail-first),
  * treats a repeated Idempotency-Key as a no-op (200, "duplicate": true),
  * validates the payload shape and writes each accepted article to --out as JSON and HTML,
  * replies {"url": "http://localhost:<port>/journal/<slug>"} like a real workflow would.
With --forward URL it behaves like the shipped n8n workflow (docs/n8n/cortex-to-convergency.json):
it passes the exact bytes and headers on to Convergency's ingest endpoint, authenticated with the
token in $CONVERGENCY_INGEST_TOKEN, and answers with Convergency's own status and receipt.
Only the standard library is used. It listens on 127.0.0.1 only.
"""
import argparse, hashlib, json, os, sys, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, HTTPServer

REQUIRED = ["schema", "article_id", "revision", "idempotency_key", "title", "slug", "abstract",
            "content_markdown", "content_html", "bibliography", "media", "approved_at"]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=5678)
    ap.add_argument("--token", required=True)
    ap.add_argument("--fail-first", type=int, default=0)
    ap.add_argument("--out", default=os.path.join(os.getcwd(), "mock-journal"))
    ap.add_argument("--forward", help="Convergency ingest URL, e.g. http://127.0.0.1:4191/ingest/v1/publications")
    args = ap.parse_args()
    forward_token = os.environ.get("CONVERGENCY_INGEST_TOKEN", "")
    if args.forward and not forward_token:
        sys.exit("--forward needs CONVERGENCY_INGEST_TOKEN in the environment")
    os.makedirs(args.out, exist_ok=True)
    state = {"seen": {}, "failures_left": args.fail_first}

    class Handler(BaseHTTPRequestHandler):
        def reply(self, status, obj):
            body = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            length = int(self.headers.get("Content-Length", 0))
            raw = self.rfile.read(length)
            got = self.headers.get("Authorization")
            if got != f"Bearer {args.token}":
                # Say why, without printing either value.
                if not got:
                    why = "no Authorization header"
                elif not got.startswith("Bearer "):
                    why = f"scheme is not Bearer (header starts {got.split(' ')[0][:12]!r})"
                elif got.strip() != got or got[7:].strip() != got[7:]:
                    why = "token has surrounding spaces or a line break"
                else:
                    why = f"token differs (received {len(got) - 7} characters, expected {len(args.token)})"
                print(f"mock-n8n: refused: {why}", file=sys.stderr, flush=True)
                return self.reply(401, {"error": "unauthorised"})
            if state["failures_left"] > 0:
                state["failures_left"] -= 1
                return self.reply(503, {"error": "simulated outage"})
            key = self.headers.get("Idempotency-Key", "")
            if args.forward:
                return self.forward(raw, key)
            if key in state["seen"]:
                return self.reply(200, {"url": state["seen"][key], "duplicate": True})
            if hashlib.sha256(raw).hexdigest() != self.headers.get("X-Cortex-Payload-SHA256"):
                return self.reply(400, {"error": "payload hash mismatch"})
            try:
                p = json.loads(raw)
            except ValueError:
                return self.reply(400, {"error": "not JSON"})
            missing = [k for k in REQUIRED if k not in p]
            if missing or p.get("schema") != "cortex.publication/v1" or p.get("idempotency_key") != key:
                return self.reply(422, {"error": "invalid payload", "missing": missing})
            url = f"http://localhost:{args.port}/journal/{p['slug']}"
            stem = os.path.join(args.out, f"{p['slug']}-r{p['revision']}")
            with open(stem + ".json", "wb") as f: f.write(raw)
            with open(stem + ".html", "w") as f:
                f.write(f"<!doctype html><meta charset=utf-8><title>{p['title']}</title>{p['content_html']}")
            state["seen"][key] = url
            print(f"published {p['slug']} r{p['revision']} ({len(raw)} bytes, {len(p['bibliography'])} refs, {len(p['media'])} media)", flush=True)
            return self.reply(200, {"url": url})

        def forward(self, raw, key):
            """What the n8n workflow does: same bytes, same headers, Convergency's answer back."""
            req = urllib.request.Request(args.forward, data=raw, method="POST", headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {forward_token}",
                "Idempotency-Key": key,
                "X-Cortex-Schema": self.headers.get("X-Cortex-Schema", ""),
                "X-Cortex-Payload-SHA256": self.headers.get("X-Cortex-Payload-SHA256", ""),
            })
            try:
                with urllib.request.urlopen(req, timeout=20) as r:
                    status, body = r.status, r.read()
            except urllib.error.HTTPError as e:
                status, body = e.code, e.read()
            except OSError as e:
                return self.reply(502, {"error": f"Convergency unreachable: {e}"})
            print(f"forwarded {key} → Convergency {status}", flush=True)
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *a):
            sys.stderr.write("mock-n8n: " + fmt % a + "\n")

    target = args.forward or args.out
    print(f"mock n8n on http://localhost:{args.port}/webhook/cortex → {target}", flush=True)
    HTTPServer(("127.0.0.1", args.port), Handler).serve_forever()

if __name__ == "__main__":
    main()
