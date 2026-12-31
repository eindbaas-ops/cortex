"""Built-in Claude: real answers over permitted passages, and drafted requirements from real code.

Two ways to reach Claude, chosen with EXPLORER_LLM (in local.env):

- `claude-code` (the default when the `claude` command exists): runs the Claude Code already signed in on this
  machine, headless, with every tool and MCP server switched off. No API key; it counts toward that account's plan.
- `anthropic`: the Anthropic API through the official SDK. Credentials come from ANTHROPIC_API_KEY or an
  `ant auth login` profile. Billed per use.
- `ollama`: a model on this computer (loopback only). Set EXPLORER_LLM_MODEL to one you have, such as a Qwen model.
- `off`: no model. Every feature that needs one says so.

EXPLORER_LLM_MODEL picks the model (default `claude-opus-5-6`; Claude Code also accepts `opus` or `sonnet`).

Claude only ever sees what the asking person may read (retrieval has already filtered it), and only ever
writes drafts: answers are shown, requirements arrive as *proposed* objects by the `claude-agent` identity, and the
owner accepts or rejects them. Nothing runs in the background; every call starts from a person's click.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import time

from .core import ApiError

DEFAULT_MODEL = "claude-opus-5-6"


def provider() -> str:
    p = (os.environ.get("EXPLORER_LLM") or "").strip().lower()
    if p in ("claude-code", "anthropic", "ollama", "off"):
        return p
    if shutil.which(os.environ.get("EXPLORER_CLAUDE_BIN") or "claude"):
        return "claude-code"
    if os.environ.get("ANTHROPIC_API_KEY") or os.environ.get("ANTHROPIC_AUTH_TOKEN"):
        return "anthropic"
    return "off"


def model() -> str:
    return (os.environ.get("EXPLORER_LLM_MODEL") or DEFAULT_MODEL).strip()


def status() -> dict:
    p = provider()
    return {"provider": p, "model": None if p == "off" else model(),
            "billing": {"claude-code": "Counts toward the Claude plan signed in to Claude Code on this machine.",
                        "anthropic": "Billed per use to the Anthropic API account.",
                        "ollama": "Runs on this computer. Nothing is billed and nothing leaves the machine.",
                        "off": None}[p],
            "how_to_change": "Set EXPLORER_LLM=claude-code, anthropic, ollama or off in explorer/local.env, then restart."}


def complete_json(system: str, prompt: str, schema: dict, max_tokens: int = 16000, timeout: int = 300) -> tuple[dict, dict]:
    """One request, one JSON object back that matches `schema`. Returns (data, meta)."""
    p = provider()
    t0 = time.perf_counter()
    if p == "off":
        raise ApiError(503, "llm_off", "No model is set up. Set EXPLORER_LLM in explorer/local.env "
                                       "(claude-code or anthropic), then restart the Explorer.")
    if p == "claude-code":
        data, meta = _claude_code(system, prompt, schema, timeout)
    elif p == "ollama":
        from . import local_models
        if not (os.environ.get("EXPLORER_LLM_MODEL") or "").strip():
            raise ApiError(503, "llm_unavailable", "Set EXPLORER_LLM_MODEL to a model Ollama has on this computer.")
        try:
            data, meta = local_models.chat_json(model(), system, prompt, schema, timeout)
        except local_models.Unavailable as e:
            raise ApiError(503, "llm_unavailable", str(e))
    else:
        data, meta = _anthropic(system, prompt, schema, max_tokens, timeout)
    meta |= {"provider": p, "model": meta.get("model") or model(), "seconds": round(time.perf_counter() - t0, 1)}
    return data, meta


def _claude_code(system, prompt, schema, timeout):
    exe = shutil.which(os.environ.get("EXPLORER_CLAUDE_BIN") or "claude")
    if not exe:
        raise ApiError(503, "llm_unavailable", "The `claude` command was not found. Install Claude Code or set EXPLORER_LLM=anthropic.")
    cmd = [exe, "-p", "--output-format", "json", "--json-schema", json.dumps(schema), "--tools", "",
           "--strict-mcp-config", "--no-session-persistence", "--system-prompt", system, "--model", model()]
    try:
        r = subprocess.run(cmd, input=prompt, capture_output=True, text=True, timeout=timeout,
                           cwd=os.environ.get("TMPDIR", "/tmp"))
    except subprocess.TimeoutExpired:
        raise ApiError(504, "llm_timeout", f"Claude did not answer within {timeout} seconds.")
    try:
        out = json.loads(r.stdout or "{}")
    except ValueError:
        raise ApiError(502, "llm_failed", f"Claude Code returned something unreadable: {(r.stderr or r.stdout)[:300]}")
    if out.get("is_error"):
        raise ApiError(502, "llm_failed", f"Claude Code: {str(out.get('result') or r.stderr)[:400]}")
    data = out.get("structured_output")
    if data is None:
        try:
            data = json.loads(out.get("result") or "")
        except ValueError:
            raise ApiError(502, "llm_failed", "Claude Code answered without the requested structure.")
    usage = out.get("usage") or {}
    models = list((out.get("modelUsage") or {}).keys())
    return data, {"model": models[0] if models else None, "input_tokens": usage.get("input_tokens"),
                  "output_tokens": usage.get("output_tokens"), "cost_usd_equivalent": out.get("total_cost_usd")}


def _anthropic(system, prompt, schema, max_tokens, timeout):
    try:
        import anthropic
    except ImportError:
        raise ApiError(503, "llm_unavailable", "The anthropic package is not installed. Run scripts/explorer setup.")
    client = anthropic.Anthropic(timeout=float(timeout))
    try:
        resp = client.beta.messages.create(
            model=model(), max_tokens=max_tokens, system=system,
            messages=[{"role": "user", "content": prompt}],
            output_config={"effort": "medium", "format": {"type": "json_schema", "schema": schema}},
            betas=["server-side-fallback-2026-07-01"], fallbacks="default",
        )
    except anthropic.AuthenticationError:
        raise ApiError(503, "llm_auth", "The Anthropic API refused the credentials. Run `ant auth login` or set ANTHROPIC_API_KEY.")
    except anthropic.RateLimitError:
        raise ApiError(429, "llm_rate_limited", "The Anthropic API is rate limiting; try again in a minute.")
    except anthropic.APIStatusError as e:
        raise ApiError(502, "llm_failed", f"Anthropic API error {e.status_code}.")
    except anthropic.APIConnectionError:
        raise ApiError(502, "llm_unreachable", "Could not reach the Anthropic API.")
    if resp.stop_reason == "refusal":
        raise ApiError(422, "llm_refused", "Claude declined this request.")
    if resp.stop_reason != "end_turn":
        raise ApiError(502, "llm_failed", f"Claude stopped early ({resp.stop_reason}).")
    text = next((b.text for b in reversed(resp.content) if b.type == "text"), "")
    try:
        data = json.loads(text)
    except ValueError:
        raise ApiError(502, "llm_failed", "Claude answered without the requested structure.")
    return data, {"model": resp.model, "input_tokens": resp.usage.input_tokens, "output_tokens": resp.usage.output_tokens}
