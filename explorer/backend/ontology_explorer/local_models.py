"""Optional models on this computer, through Ollama. Off unless you switch them on; nothing depends on them.

- EXPLORER_EMBED_MODEL=bge-m3   ranks passages by meaning, next to the deterministic baseline.
- EXPLORER_LLM=ollama and EXPLORER_LLM_MODEL=qwen3.5:9b-q4_K_M   answers "Ask" with a local model.

Only loopback addresses are accepted, so text never leaves this machine. Permissions are applied before a passage
gets here: the caller passes only what the asking identity may read.
"""
from __future__ import annotations

import hashlib
import json
import math
import os
import urllib.error
import urllib.request
from collections import OrderedDict
from urllib.parse import urlparse

DEFAULT_URL = "http://127.0.0.1:11434"
_CACHE: OrderedDict[tuple[str, str], list[float]] = OrderedDict()
_CACHE_MAX = 20000


class Unavailable(Exception):
    pass


def base_url() -> str:
    url = (os.environ.get("EXPLORER_OLLAMA_URL") or DEFAULT_URL).rstrip("/")
    u = urlparse(url)
    if u.scheme != "http" or u.hostname not in ("127.0.0.1", "localhost", "::1"):
        raise Unavailable("EXPLORER_OLLAMA_URL must point at this computer (127.0.0.1).")
    return url


def embed_model() -> str | None:
    return (os.environ.get("EXPLORER_EMBED_MODEL") or "").strip() or None


def _post(path: str, body: dict, timeout: float) -> dict:
    req = urllib.request.Request(base_url() + path, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    # no proxies: a proxy setting must not carry passages off this machine
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(req, timeout=timeout) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        raise Unavailable(f"Ollama answered {e.code}: {e.read()[:200].decode(errors='replace')}")
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise Unavailable(f"Ollama is not reachable on this computer ({getattr(e, 'reason', e)}).")


def embed(texts: list[str], timeout: float = 60) -> list[list[float]]:
    m = embed_model()
    if not m:
        raise Unavailable("No embedding model is set (EXPLORER_EMBED_MODEL).")
    keys = [(m, hashlib.sha256(t.encode()).hexdigest()) for t in texts]
    found = {k: _CACHE[k] for k in keys if k in _CACHE}
    todo = {k: t for k, t in zip(keys, texts) if k not in found}
    items = list(todo.items())
    for i in range(0, len(items), 64):
        part = items[i:i + 64]
        vecs = _post("/api/embed", {"model": m, "input": [t for _, t in part]}, timeout).get("embeddings") or []
        if len(vecs) != len(part):
            raise Unavailable("The embedding model returned an unexpected number of vectors.")
        for (k, _), v in zip(part, vecs):
            n = math.sqrt(sum(x * x for x in v)) or 1.0
            found[k] = _CACHE[k] = [x / n for x in v]
    while len(_CACHE) > _CACHE_MAX:
        _CACHE.popitem(last=False)
    return [found[k] for k in keys]


def rank(query: str, passages: list[tuple[dict, dict]], limit: int = 5) -> dict:
    """Passages closest in meaning. Never raises: without a model it says why and the baseline stands."""
    if not embed_model():
        return {"status": "off", "model": None, "passages": [], "detail": "Set EXPLORER_EMBED_MODEL to switch this on."}
    try:
        vecs = embed([query] + [f"{p['heading'] or ''}\n{p['body']}".strip() for _, p in passages])
    except Unavailable as e:
        return {"status": "unavailable", "model": embed_model(), "passages": [], "detail": str(e)}
    q = vecs[0]
    scored = sorted(((sum(a * b for a, b in zip(q, v)), s, p) for v, (s, p) in zip(vecs[1:], passages)),
                    key=lambda x: (-x[0], x[1]["stable_id"], x[2]["ordinal"]))
    return {"status": "ok", "model": embed_model(), "detail": "Closest in meaning. Shown for comparison, not used for the answer.",
            "passages": [{"source": s["stable_id"], "source_id": str(s["id"]), "title": s["title"], "locator": p["locator"],
                          "heading": p["heading"], "text": p["body"], "similarity": round(sim, 3)} for sim, s, p in scored[:limit]]}


def chat_json(model: str, system: str, prompt: str, schema: dict, timeout: int) -> tuple[dict, dict]:
    out = _post("/api/chat", {"model": model, "stream": False, "think": False, "format": schema,
                              "options": {"temperature": 0},
                              "messages": [{"role": "system", "content": system}, {"role": "user", "content": prompt}]}, timeout)
    try:
        data = json.loads((out.get("message") or {}).get("content") or "")
    except ValueError:
        raise Unavailable("The local model answered without the requested structure.")
    return data, {"model": out.get("model") or model, "input_tokens": out.get("prompt_eval_count"), "output_tokens": out.get("eval_count")}
