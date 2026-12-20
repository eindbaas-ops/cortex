"""Preview of an AUTARCH engineering request for an approved baseline.

Headings mirror .github/ISSUE_TEMPLATE/engineering-request.md in eindbaas-ops/autarch-engineering
(observed 2026-12-20, commit f30597c) and the FIELDS table of tools/intake_sync.py. Fields Explorer has
no recorded value for are shown as MISSING rather than invented; intake_sync.py would reject such a
request. This module never calls GitHub: a preview creates no issue and dispatches no agent.
"""
from __future__ import annotations

from sqlalchemy.engine import Connection

from .spec_export import regenerate

TEMPLATE_SOURCE = {"repository": "eindbaas-ops/autarch-engineering",
                   "path": ".github/ISSUE_TEMPLATE/engineering-request.md", "observed_commit": "f30597c",
                   "labels": ["autarch:intake", "stage:submitted"], "title_prefix": "[INTAKE] "}

FIELDS = [
    ("requester", "Requesting department or bot"),
    ("problem", "Business problem"),
    ("outcome", "Desired outcome"),
    ("workflow", "Existing workflow"),
    ("automation", "Proposed automation opportunity"),
    ("frequency", "Estimated frequency of use"),
    ("savings", "Estimated time or cost savings"),
    ("inputs", "Required inputs"),
    ("outputs", "Required outputs"),
    ("systems", "Relevant systems"),
    ("acceptance", "Acceptance criteria"),
    ("dependencies", "Dependencies"),
    ("security", "Security and permission requirements"),
]
MISSING = "_MISSING: not recorded in Explorer. Fill this in yourself; Explorer does not estimate it._"


def preview(conn: Connection, actor: dict, baseline_id) -> dict:
    ex = regenerate(conn, actor, baseline_id)
    spec, b = ex["spec"], ex["baseline"]
    f = spec["feature"]
    attrs = {}
    from .db import row
    fa = row(conn, "select attributes from design_object where id=:f", f=b["feature_id"])["attributes"]
    attrs.update(fa)

    def bullets(xs):
        return "\n".join(f"- {x}" for x in xs) if xs else ""

    acceptance = []
    for r in spec["requirements"]:
        for c in r["acceptance_criteria"]:
            acceptance.append(f"- [ ] **{r['id']} / {c['id']}**: Given {c['given']}, when {c['when']}, then {c['then']}")
    deps = sorted({d for r in spec["requirements"] for d in r["depends_on"]})
    deps_text = bullets([f"{d}" for d in deps] + [f"Unresolved: {u['object']}: {u['question']}" for u in spec["unresolved_questions"]])
    values = {
        "requester": attrs.get("requesting_department", ""),
        "problem": f["problem"],
        "outcome": f["outcome"],
        "workflow": f["current_process"],
        "automation": "\n".join(filter(None, [
            f"Implement the approved scope of {f['id']} {f['title']}.",
            bullets(f["scope"]),
            f"Approved specification: baseline v{b['version_no']} `{b['id']}`, JSON SHA-256 `{b['content_sha256']}` "
            f"(`{spec['$schema']}`)."])),
        "frequency": attrs.get("frequency", ""),
        "savings": attrs.get("savings", ""),
        "inputs": bullets(attrs.get("inputs", [])),
        "outputs": bullets(attrs.get("outputs", [])),
        "systems": bullets(attrs.get("systems", [])),
        "acceptance": "\n".join(acceptance),
        "dependencies": deps_text,
        "security": attrs.get("security", ""),
    }
    missing = [label for key, label in FIELDS if not (values[key] or "").strip()]
    body = []
    for key, label in FIELDS:
        body.append(f"### {label}\n\n{values[key].strip() if (values[key] or '').strip() else MISSING}\n")
    body.append("### Evidence and delivery (updated later)\n\n_Left for the engineering lifecycle. Explorer records "
                "evidence against the baseline; this preview claims none._\n")
    return {
        "title": TEMPLATE_SOURCE["title_prefix"] + f"{f['id']} {f['title']}",
        "labels": TEMPLATE_SOURCE["labels"],
        "body": "\n".join(body),
        "missing_fields": missing,
        "intake_would_accept": not missing,
        "template_source": TEMPLATE_SOURCE,
        "created_external_issue": False,
        "note": ("Preview only. Nothing was sent to GitHub, no issue exists and no agent was dispatched. An approved design "
                 "is not authority to execute: Product Owner triage and the Paperclip lifecycle still apply."),
    }
