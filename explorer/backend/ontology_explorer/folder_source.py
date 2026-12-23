"""Real sources from a folder on this machine (Markdown and plain text).

Read-only: files are opened for reading and never written, moved or deleted. A file is one source and its
headings are its passages. A changed file becomes a new revision of the same source, and a file that disappeared
is archived with its history kept. The folder must lie inside an allowed root: EXPLORER_FOLDER_ROOTS, a list of
paths separated by the OS path separator, which defaults to the home directory. Symbolic links are not followed.
File content is treated as untrusted text.
"""
from __future__ import annotations

import fnmatch
import hashlib
import os
import re
from datetime import datetime, timezone
from pathlib import Path

from .core import ApiError

DEFAULT_INCLUDE = ["*.md", "*.markdown", "*.txt"]
SKIP_DIRS = {".git", ".hg", ".svn", "node_modules", ".obsidian", ".trash", ".venv", "venv", "__pycache__", ".data",
             "dist", "build", ".build", ".swiftpm", ".next", ".cache", ".idea", ".vscode"}
MAX_FILES = 5000
MAX_BYTES = 1_000_000
CHUNK = 1800
NL = {"de", "het", "een", "en", "van", "niet", "voor", "dat", "met", "zijn", "wordt", "ook", "maar", "bij", "naar", "deze"}
EN = {"the", "and", "of", "to", "for", "that", "with", "this", "is", "are", "not", "be", "from", "by", "on", "it"}
HEADING = re.compile(r"^(#{1,4})\s+(.+?)\s*#*\s*$")
WIKILINK = re.compile(r"\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\]")


def allowed_roots() -> list[Path]:
    raw = os.environ.get("EXPLORER_FOLDER_ROOTS") or str(Path.home())
    return [Path(p).expanduser().resolve() for p in raw.split(os.pathsep) if p.strip()]


def check_path(path: str) -> Path:
    if not path or not path.strip():
        raise ApiError(422, "invalid_path", "Give the full path of a folder on this machine.")
    p = Path(path.strip()).expanduser()
    if not p.is_absolute():
        raise ApiError(422, "invalid_path", "Give a full path, starting with / or ~.")
    p = p.resolve()
    if not p.is_dir():
        raise ApiError(422, "not_a_folder", f"{p} is not a folder on this machine.")
    roots = allowed_roots()
    if not any(p == r or r in p.parents for r in roots):
        raise ApiError(403, "outside_allowed_roots",
                       f"{p} is outside the folders the Explorer may read ({', '.join(map(str, roots))}). "
                       "Set EXPLORER_FOLDER_ROOTS to allow another location.")
    return p


def language(text: str) -> str:
    words = re.findall(r"[a-zà-ÿ]+", text.lower())[:600]
    nl, en = sum(w in NL for w in words), sum(w in EN for w in words)
    return "nl" if nl > en else "en"


def _clean(text: str) -> str:
    text = WIKILINK.sub(lambda m: m.group(2) or m.group(1), text)
    return text.replace("\r\n", "\n").replace("\x00", "")


def _front_matter(text: str) -> tuple[dict, str]:
    if not text.startswith("---\n"):
        return {}, text
    end = text.find("\n---", 4)
    if end < 0:
        return {}, text
    meta = {}
    for line in text[4:end].splitlines():
        m = re.match(r"^([A-Za-z_][\w-]*):\s*(.*)$", line)
        if m:
            meta[m.group(1).lower()] = m.group(2).strip().strip("\"'")
    return meta, text[end + 4:].lstrip("\n")


def _chunks(heading: str, body: str) -> list[dict]:
    body = body.strip()
    if not body:
        return []
    if len(body) <= CHUNK:
        return [{"heading": heading, "body": body}]
    out, cur = [], ""
    for para in re.split(r"\n\s*\n", body):
        if cur and len(cur) + len(para) > CHUNK:
            out.append(cur)
            cur = ""
        cur = (cur + "\n\n" + para).strip() if cur else para.strip()
        while len(cur) > CHUNK * 2:  # one very long paragraph
            out.append(cur[:CHUNK])
            cur = cur[CHUNK:]
    if cur:
        out.append(cur)
    return [{"heading": heading if i == 0 else f"{heading} (cont. {i + 1})".strip(), "body": b} for i, b in enumerate(out)]


def parse(name: str, text: str) -> tuple[str, list[dict], dict]:
    """File text → (title, passages, front matter). Markdown headings split passages; other text splits by paragraph."""
    text = _clean(text)
    meta, text = _front_matter(text) if name.lower().endswith((".md", ".markdown")) else ({}, text)
    title = meta.get("title") or ""
    sections, heading, buf = [], "", []
    in_code = False
    is_md = name.lower().endswith((".md", ".markdown"))
    for line in text.split("\n"):
        if line.strip().startswith("```"):
            in_code = not in_code
        m = HEADING.match(line) if is_md and not in_code else None
        if m:
            sections.append((heading, "\n".join(buf)))
            heading, buf = m.group(2).strip(), []
            if not title and len(m.group(1)) == 1:
                title = heading
        else:
            buf.append(line)
    sections.append((heading, "\n".join(buf)))
    passages = []
    for h, b in sections:
        passages.extend(_chunks(h[:200], b))
    if not title:
        title = Path(name).stem.replace("-", " ").replace("_", " ").strip() or name
    lang = language(text)
    for ps in passages:
        ps["lang"] = lang
    return title[:300], passages[:500], meta


def scan(config: dict) -> tuple[list[dict], list[dict]]:
    """Read the folder. Returns (records in the ingest contract, skipped files with reasons)."""
    root = check_path(config.get("path", ""))
    include = config.get("include") or DEFAULT_INCLUDE
    sens = config.get("sensitivity") if config.get("sensitivity") in ("public", "internal", "restricted") else "internal"
    lifecycle = "approved" if config.get("trust") == "approved" else "reviewed"
    records, skipped, n = [], [], 0
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and not d.startswith("."))
        for fn in sorted(filenames):
            if fn.startswith(".") or not any(fnmatch.fnmatch(fn.lower(), pat) for pat in include):
                continue
            full = Path(dirpath) / fn
            rel = full.relative_to(root).as_posix()
            if full.is_symlink():
                skipped.append({"file": rel, "reason": "symbolic link (not followed)"})
                continue
            n += 1
            if n > int(config.get("max_files") or MAX_FILES):
                raise ApiError(422, "too_many_files", f"More than {MAX_FILES} matching files under {root}. Choose a narrower folder.")
            st = full.stat()
            if st.st_size > MAX_BYTES:
                skipped.append({"file": rel, "reason": f"larger than {MAX_BYTES // 1000} kB"})
                continue
            raw = full.read_bytes()
            if b"\x00" in raw[:4096]:
                skipped.append({"file": rel, "reason": "binary content"})
                continue
            text = raw.decode("utf-8", errors="replace")
            title, passages, meta = parse(fn, text)
            if not passages:
                skipped.append({"file": rel, "reason": "no text"})
                continue
            mtime = datetime.fromtimestamp(st.st_mtime, tz=timezone.utc)
            digest = hashlib.sha256(raw).hexdigest()
            records.append({"source_system": "folder", "external_id": rel, "external_revision": digest[:16],
                            "title": title, "updated_at": mtime.isoformat(timespec="seconds"),
                            "locator": f"file://{full}", "doc_type": meta.get("type") or ("note" if fn.lower().endswith((".md", ".markdown")) else "text"),
                            "sensitivity": sens, "lifecycle": lifecycle, "language": passages[0]["lang"],
                            "passages": passages})
    return records, skipped
