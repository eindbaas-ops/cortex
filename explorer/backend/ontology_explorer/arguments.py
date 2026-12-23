"""Arguments stored in the model: propositions, the argument that connects them, and the solver's verdict.

record(): checks an argument with logic.check_argument() and stores it. Each premise and the conclusion become a
proposition object (natural language plus the formula); the argument object carries the verdict, the explanation
and any countermodel. Links: premise_of, concludes, and formalizes (to the concept, claim or question the logic
makes precise). Anything an agent records is 'proposed' until the owner accepts it.

recheck(): reads the argument's current premise and conclusion propositions again (a person may have edited a
formula) and stores a fresh verdict.
"""
from __future__ import annotations

from datetime import datetime, timezone

from . import core, logic
from .core import ApiError
from .db import row, rows


def _status(conn, actor) -> str:
    kind = row(conn, "select kind from app_user where id=:u", u=actor["id"])
    return "proposed" if kind and kind["kind"] == "service" else "draft"


def _find(conn, actor, p, ref: str) -> dict:
    o = row(conn, f"""select {core.OBJECT_COLS} from design_object o where o.project_id=:p and o.retired_at is null
                      and (o.stable_id=:r or cast(o.id as text)=:r) and {core.visible_sql('o')}""", p=p["id"], r=str(ref), u=actor["id"])
    if not o:
        raise ApiError(404, "not_found", f"No {ref} in {p['key']}.")
    return o


def record(conn, actor, project_id, title: str, natural: str, premises: list[dict], conclusion: dict,
           symbols: str = "", formalizes: list[str] | None = None, rationale: str = "") -> dict:
    p = core.load_project(conn, actor, project_id, write=True)
    if not premises or not conclusion or not conclusion.get("formal"):
        raise ApiError(422, "incomplete_argument", "An argument needs premises and a conclusion, each with a formula.")
    result = logic.check_argument([x["formal"] for x in premises], conclusion["formal"])
    status = _status(conn, actor)
    why = f"Recorded by {actor['handle']}" + (f": {rationale}" if rationale else "")
    targets = [_find(conn, actor, p, r) for r in (formalizes or [])[:10]]

    def prop(x, role):
        return core.create_object(conn, actor, p["id"], "proposition", (x.get("natural") or x["formal"])[:300],
                                  {"natural": x.get("natural", ""), "formal": x["formal"], "symbols": symbols, "role": role,
                                   "reason": why[:4000]}, status=status, reason=why[:500])

    prem = [prop(x, x.get("role") or "premise") for x in premises[:40]]
    concl = prop(conclusion, "conclusion")
    arg = core.create_object(conn, actor, p["id"], "argument", title[:300] or (conclusion.get("natural") or "Argument")[:300], {
        "natural": natural, "premises": [x["formal"] for x in premises], "conclusion": conclusion["formal"], "symbols": symbols,
        "verdict": result["verdict"], "explanation": result["explanation"], "countermodel": result.get("countermodel") or {},
        "checked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"), "checker": result["checker"],
        "reason": why[:4000]}, status=status, reason=why[:500])
    conf = "inferred" if status == "proposed" else "confirmed"
    for i, pr in enumerate(prem):
        core.create_link(conn, actor, "premise_of", pr["id"], arg["id"], conf, f"Premise {i + 1}", reason=why[:500])
    core.create_link(conn, actor, "concludes", arg["id"], concl["id"], conf, "Conclusion", reason=why[:500])
    if result["verdict"] == "valid":
        for i in result.get("uses_premises") or []:
            core.create_link(conn, actor, "entails", prem[i - 1]["id"], concl["id"], conf,
                             f"Checked by {result['checker']}: needed for the conclusion.", reason=why[:500])
    for t in targets:
        core.create_link(conn, actor, "formalizes", arg["id"], t["id"], conf, rationale[:2000] or "States this idea precisely.",
                         reason=why[:500])
    return {"argument": arg["stable_id"], "argument_id": str(arg["id"]), "status": status,
            "premises": [x["stable_id"] for x in prem], "conclusion": concl["stable_id"],
            "formalizes": [t["stable_id"] for t in targets], "check": result}


def recheck(conn, actor, argument_id) -> dict:
    a = row(conn, f"select {core.OBJECT_COLS} from design_object o where o.id=cast(:i as uuid) and o.type_key='argument'", i=str(argument_id))
    if not a:
        raise ApiError(404, "not_found", "No such argument.")
    core.load_project(conn, actor, a["project_id"], write=True)
    prem = rows(conn, """select o.id, o.stable_id, o.attributes->>'formal' as formal from design_link l join design_object o on o.id=l.source_id
                         where l.target_id=:a and l.type_key='premise_of' and l.retired_at is null and o.retired_at is null
                         order by o.stable_id""", a=a["id"])
    concl = row(conn, """select o.attributes->>'formal' as formal from design_link l join design_object o on o.id=l.target_id
                         where l.source_id=:a and l.type_key='concludes' and l.retired_at is null and o.retired_at is null""", a=a["id"])
    premises = [x["formal"] for x in prem if x["formal"]] or a["attributes"].get("premises") or []
    conclusion = (concl or {}).get("formal") or a["attributes"].get("conclusion")
    result = logic.check_argument(premises, conclusion)
    attrs = {**a["attributes"], "premises": premises, "conclusion": conclusion, "verdict": result["verdict"],
             "explanation": result["explanation"], "countermodel": result.get("countermodel") or {},
             "checked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"), "checker": result["checker"]}
    core.update_object(conn, actor, a["id"], a["lock_version"], {"attributes": attrs}, "Checked again")
    return {"argument": a["stable_id"], "check": result}
