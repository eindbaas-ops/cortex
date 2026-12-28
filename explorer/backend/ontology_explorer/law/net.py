"""Downloads from the official services. Polite by design: few connections, retries with a pause, and for the
courts' service a hard ceiling below its published limit of 10 calls per second."""
from __future__ import annotations

import threading
import time

import httpx

from ..core import ApiError

HEADERS = {"User-Agent": "ontology-explorer-law/1.0"}
_client: httpx.Client | None = None
_lock = threading.Lock()
_last: dict[str, float] = {}
MIN_GAP = {"data.rechtspraak.nl": 0.2}  # five calls per second


def client() -> httpx.Client:
    global _client
    with _lock:
        if _client is None:
            _client = httpx.Client(timeout=60, follow_redirects=True, headers=HEADERS,
                                   limits=httpx.Limits(max_connections=8))
    return _client


def _wait(host: str) -> None:
    gap = MIN_GAP.get(host)
    if not gap:
        return
    with _lock:
        at = max(time.monotonic(), _last.get(host, 0) + gap)
        _last[host] = at
    time.sleep(max(0, at - time.monotonic()))


def get(url: str, params: dict | list | None = None, headers: dict | None = None, missing_ok: bool = False) -> httpx.Response | None:
    host = httpx.URL(url).host
    err = ""
    for attempt in range(4):
        _wait(host)
        try:
            r = client().get(url, params=params, headers=headers)
            if r.status_code == 200:
                return r
            err = f"answered {r.status_code}"
            if r.status_code in (400, 404, 406, 410):
                if missing_ok:
                    return None
                break
        except httpx.HTTPError as e:
            err = type(e).__name__
        if attempt < 3:
            time.sleep(1.5 * 2 ** attempt)
    raise ApiError(502, "source_unavailable", f"The official source {host} {err}. Nothing was changed; try again later.")


def head_of(url: str, limit: int = 60000) -> str:
    """The first part of a large file. Law information files run to tens of megabytes; the names are at the top."""
    try:
        with client().stream("GET", url) as r:
            if r.status_code != 200:
                return ""
            buf = b""
            for chunk in r.iter_bytes():
                buf += chunk
                if len(buf) >= limit:
                    break
        return buf.decode("utf-8", errors="ignore")
    except httpx.HTTPError:
        return ""
