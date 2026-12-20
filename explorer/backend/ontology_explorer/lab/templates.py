"""Contribution templates and their validators.

Text templates are Markdown with required '## ' sections and a few measurable rules. Table templates keep
rows in `structured`. Validation explains what to fix; it never judges quality, which needs a reviewer.
"""
from __future__ import annotations

import re

SRC_REF = re.compile(r"\bSRC-\d{3,}\b")
SECRET = re.compile(r"(xox[abpr]-[A-Za-z0-9-]{6,}|Bearer\s+[A-Za-z0-9._-]{12,}|api[_-]?key\s*[:=]\s*\S{6,}|"
                    r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|\b\d{9,}\b)", re.I)

TEXT = {
    "discovery": ["Interview summary", "Sources inventory", "Audiences", "Recurring questions", "Needs", "Pain points"],
    "policy": ["Summary", "Scope", "Rule", "Owner", "Effective date", "Sources"],
    "procedure": ["Summary", "Scope", "Steps", "Evidence", "Owner", "Effective date", "Sources"],
    "decision_record": ["Question", "IT question", "Security question", "Legal question", "Options", "Decision",
                        "Rationale", "Objections"],
    "faq": ["Question", "Short answer", "Details", "Sources", "Review date"],
    "incident_lesson": ["What happened", "Impact", "Cause", "What we change", "Owner", "Sources"],
    "style_guide": ["Titles", "Summaries", "Scope", "Dates", "Citations", "Terms", "Examples"],
    "announcement": ["What changed", "Who it affects", "Where to ask"],
    "metadata_template": ["Required fields", "Optional fields", "Allowed values", "Who fills it in"],
    "vendor_escalation": ["Summary", "Impact", "Steps to reproduce", "Evidence (redacted)", "What we need"],
    "onboarding_kit": ["Facilitator script", "Walkthrough", "Champion responsibilities", "Practice submission",
                       "Feedback form", "Handover checklist"],
    "vendor_memo": ["Observed gap", "Evidence", "Impact", "Request"],
    "briefing": ["Problem", "Design", "What it changes for your team", "Risks", "Ask"],
    "escalation_route": ["When to escalate", "First contact", "Second contact", "What to include"],
    "ownership": ["Content", "Owner", "Steward", "Review cadence"],
}
TABLES = {
    "access_matrix": ["principal", "kind", "purpose", "allowed_sources", "restrictions", "exception_owner", "review_cadence"],
    "fit_gap": ["dimension", "need", "observed_or_documented", "evidence_type", "gap", "severity"],
    "data_dictionary": ["field", "definition", "required", "allowed_values", "example"],
}
WORD_LIMITS = {("procedure", "Summary"): 60, ("policy", "Summary"): 60, ("faq", "Short answer"): 50,
               ("announcement", None): 200, ("vendor_memo", None): 300}
FIT_GAP_DIMENSIONS = ["ingestion", "permissions", "freshness", "retrieval", "auditability", "operating burden", "vendor dependence"]

LABELS = {"discovery": "Discovery notes", "nav_tree": "Navigation tree", "policy": "Policy", "procedure": "Procedure",
          "decision_record": "Decision record", "faq": "FAQ", "incident_lesson": "Incident lesson", "style_guide": "Style guide",
          "announcement": "Staff announcement", "data_dictionary": "Data dictionary", "metadata_template": "Metadata template",
          "access_matrix": "Access matrix", "vendor_escalation": "Vendor escalation", "onboarding_kit": "Onboarding kit",
          "fit_gap": "Fit-gap assessment", "vendor_memo": "Vendor feedback memo", "briefing": "Briefing outline",
          "escalation_route": "Escalation route", "ownership": "Ownership record", "other": "Other"}


def skeleton(template: str) -> dict:
    if template in TEXT:
        return {"body": "\n\n".join(f"## {s}\n" for s in TEXT[template])}
    if template in TABLES:
        return {"structured": {"columns": TABLES[template], "rows": []}}
    if template == "nav_tree":
        return {"structured": {"tree": [{"label": "Home", "children": []}]}}
    return {"body": ""}


def sections(body: str) -> dict:
    out, cur = {}, None
    for line in (body or "").splitlines():
        m = re.match(r"^##\s+(.+?)\s*$", line)
        if m:
            cur = m.group(1).strip()
            out[cur] = []
        elif cur is not None:
            out[cur].append(line)
    return {k: "\n".join(v).strip() for k, v in out.items()}


def words(s: str) -> int:
    return len(re.findall(r"\w+", s or ""))


def validate(template: str, attributes: dict, known_sources: set[str] | None = None) -> list[dict]:
    """Return checks: {id, label, passed, detail}."""
    out = []
    body = attributes.get("body") or ""
    if template in TEXT:
        sec = sections(body)
        for s in TEXT[template]:
            ok = bool(sec.get(s, "").strip())
            out.append({"id": f"section:{s}", "label": f"Section “{s}” is filled in", "passed": ok,
                        "detail": "" if ok else f"Add text under '## {s}'."})
        for (t, s), limit in WORD_LIMITS.items():
            if t != template:
                continue
            n = words(sec.get(s, "")) if s else words(body)
            out.append({"id": f"limit:{s or 'all'}", "label": f"{s or 'Whole text'} is at most {limit} words",
                        "passed": 0 < n <= limit, "detail": f"{n} words."})
        if template in ("policy", "procedure", "faq", "incident_lesson", "vendor_memo", "decision_record"):
            refs = set(SRC_REF.findall(body))
            ok = bool(refs) and (known_sources is None or refs <= known_sources)
            unknown = sorted(refs - known_sources) if known_sources is not None else []
            out.append({"id": "citations", "label": "Cites at least one existing source (SRC-…)", "passed": ok,
                        "detail": (f"Unknown: {', '.join(unknown)}." if unknown else ("" if refs else "No SRC- reference found."))})
        if template in ("policy", "procedure"):
            ok = bool(re.search(r"\b20\d{2}-\d{2}-\d{2}\b", sec.get("Effective date", "")))
            out.append({"id": "date", "label": "Effective date is written as YYYY-MM-DD", "passed": ok, "detail": ""})
        if template == "procedure":
            steps = [l for l in sec.get("Steps", "").splitlines() if re.match(r"^\s*\d+[.)]\s+\S", l)]
            out.append({"id": "steps", "label": "Steps are numbered (at least three)", "passed": len(steps) >= 3,
                        "detail": f"{len(steps)} numbered steps."})
        if template in ("vendor_escalation", "vendor_memo"):
            leaks = SECRET.findall(body)
            out.append({"id": "redaction", "label": "No credentials, e-mail addresses or long identifiers",
                        "passed": not leaks, "detail": f"Redact: {', '.join(sorted(set(l if isinstance(l, str) else l[0] for l in leaks)))[:200]}" if leaks else ""})
    elif template in TABLES:
        st = attributes.get("structured") or {}
        rows_ = st.get("rows") or []
        cols = TABLES[template]
        out.append({"id": "rows", "label": "Has at least one row", "passed": bool(rows_), "detail": f"{len(rows_)} rows."})
        empty = [f"row {i + 1}: {c}" for i, r in enumerate(rows_) for c in cols if not str(r.get(c, "")).strip()]
        out.append({"id": "complete", "label": "Every cell is filled in", "passed": bool(rows_) and not empty,
                    "detail": ("Empty: " + ", ".join(empty[:8]) + ("…" if len(empty) > 8 else "")) if empty else ""})
        if template == "fit_gap":
            dims = {str(r.get("dimension", "")).strip().lower() for r in rows_}
            missing = [d for d in FIT_GAP_DIMENSIONS if d not in dims]
            out.append({"id": "dimensions", "label": "Covers all seven dimensions", "passed": not missing,
                        "detail": ("Missing: " + ", ".join(missing)) if missing else ""})
            bad = [str(r.get("dimension")) for r in rows_ if str(r.get("evidence_type", "")).strip().lower()
                   not in ("documented", "tested", "assumption")]
            out.append({"id": "evidence_type", "label": "Each row says documented, tested or assumption", "passed": bool(rows_) and not bad,
                        "detail": ("Fix: " + ", ".join(bad)) if bad else ""})
    elif template == "nav_tree":
        tree = (attributes.get("structured") or {}).get("tree") or []

        def depth(nodes):
            return 0 if not nodes else 1 + max(depth(n.get("children") or []) for n in nodes)
        d = depth(tree)
        out.append({"id": "depth", "label": "Tree has at least two levels", "passed": d >= 2, "detail": f"Depth {d}."})
        targets = []

        def walk(nodes):
            for n in nodes:
                if n.get("target"):
                    targets.append(n["target"])
                walk(n.get("children") or [])
        walk(tree)
        out.append({"id": "targets", "label": "Leaves point to real records (target IDs)", "passed": len(targets) >= 3,
                    "detail": f"{len(targets)} targets: {', '.join(targets[:6])}"})
    return out
