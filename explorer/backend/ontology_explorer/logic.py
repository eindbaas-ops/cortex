"""Formal logic for ideas: parse first-order formulas and check them with a real solver (Z3).

The notation is meant to be typed by a person or by Claude:

    forall x. Granted(a, x) -> CanRevoke(a, x)        quantifiers: forall / exists (or ∀ / ∃), then variables, then . or ,
    ~P | (Q & R)                                      not: ~ ! ¬ not   and: & ∧ and   or: | ∨ or
    A -> B,  A <-> B                                  implies: -> →    iff: <-> ↔
    Owner(x) = Owner(y),  a != b                      equality between terms
    Raining                                           a predicate with no arguments is a plain proposition

Predicates start with a capital letter. Lower-case names are individuals (constants) unless a quantifier binds them;
a lower-case name followed by brackets is a function, e.g. owner(x). Everything lives in one domain of "things".

check_argument() says whether the conclusion follows from the premises: valid (and which premises it needs),
invalid (with a small countermodel: a situation where every premise holds and the conclusion fails), or undecided
(first-order logic is undecidable, so the solver may give up within its time limit). It also says when the premises
contradict each other, because then anything follows and "valid" means nothing.
"""
from __future__ import annotations

import itertools
import re

from .core import ApiError

TOKEN = re.compile(r"\s*(?:(<->|↔)|(->|→)|(!=|≠)|(=)|([~!¬])|(&|∧)|(\||∨)|(∀)|(∃)|([(),.])|([A-Za-z_][A-Za-z0-9_']*))")
KEYWORDS = {"forall": "FORALL", "exists": "EXISTS", "not": "NOT", "and": "AND", "or": "OR", "true": "TRUE", "false": "FALSE",
            "implies": "IMP", "iff": "IFF"}


class LogicError(ApiError):
    def __init__(self, message: str, formula: str = ""):
        super().__init__(422, "formula_error", message + (f" In: {formula}" if formula else ""))


def _tokens(s: str) -> list[tuple[str, str]]:
    out, pos = [], 0
    s = s.strip()
    while pos < len(s):
        m = TOKEN.match(s, pos)
        if not m or m.end() == pos:
            raise LogicError(f"I can't read '{s[pos:pos + 12]}'.", s)
        pos = m.end()
        kinds = ["IFF", "IMP", "NEQ", "EQ", "NOT", "AND", "OR", "FORALL", "EXISTS", "PUNCT", "NAME"]
        for k, g in zip(kinds, m.groups()):
            if g is not None:
                if k == "NAME" and g.lower() in KEYWORDS:
                    out.append((KEYWORDS[g.lower()], g))
                else:
                    out.append((k, g))
                break
    return out


class _Parser:
    """Recursive descent into a small tree: ('pred', name, [terms]) ('eq', t1, t2) ('not', f) ('and', a, b) ...
    Terms: ('var', name) ('const', name) ('fun', name, [terms])."""

    def __init__(self, text: str):
        self.text, self.t, self.i = text, _tokens(text), 0

    def peek(self, k=None, v=None):
        if self.i >= len(self.t):
            return None
        tk = self.t[self.i]
        if k and tk[0] != k:
            return None
        if v and tk[1] != v:
            return None
        return tk

    def take(self, k=None, v=None):
        tk = self.peek(k, v)
        if not tk:
            want = v or k
            got = self.t[self.i][1] if self.i < len(self.t) else "the end"
            raise LogicError(f"Expected {want} but found {got}.", self.text)
        self.i += 1
        return tk

    def parse(self):
        f = self.formula(set())
        if self.i != len(self.t):
            raise LogicError(f"Unexpected '{self.t[self.i][1]}'.", self.text)
        return f

    def formula(self, bound):
        a = self.imp(bound)
        while self.peek("IFF"):
            self.take()
            a = ("iff", a, self.imp(bound))
        return a

    def imp(self, bound):
        a = self.disj(bound)
        if self.peek("IMP"):
            self.take()
            return ("imp", a, self.imp(bound))
        return a

    def disj(self, bound):
        a = self.conj(bound)
        while self.peek("OR"):
            self.take()
            a = ("or", a, self.conj(bound))
        return a

    def conj(self, bound):
        a = self.unary(bound)
        while self.peek("AND"):
            self.take()
            a = ("and", a, self.unary(bound))
        return a

    def unary(self, bound):
        if self.peek("NOT"):
            self.take()
            return ("not", self.unary(bound))
        if self.peek("FORALL") or self.peek("EXISTS"):
            q = "forall" if self.take()[0] == "FORALL" else "exists"
            names = []
            # variables: lower-case names, separated by spaces or commas, ended by "." (or by the formula itself)
            while True:
                tk = self.peek()
                if tk and tk[0] == "NAME" and tk[1][0].islower():
                    names.append(self.take()[1])
                elif tk and tk[1] == "," and names:
                    self.take()
                else:
                    break
            if not names:
                raise LogicError(f"'{q}' needs at least one variable.", self.text)
            if self.peek("PUNCT", "."):
                self.take()
            return (q, names, self.formula(bound | set(names)))
        if self.peek("TRUE"):
            self.take()
            return ("true",)
        if self.peek("FALSE"):
            self.take()
            return ("false",)
        if self.peek("PUNCT", "("):
            # a bracketed formula, or the left term of an equality like (f(x)) = y is not supported: keep it simple
            self.take()
            f = self.formula(bound)
            self.take("PUNCT", ")")
            return f
        name = self.take("NAME")[1]
        if name[0].isupper():
            args = self.args(bound) if self.peek("PUNCT", "(") else []
            return ("pred", name, args)
        left = self.term_from(name, bound)
        if self.peek("EQ") or self.peek("NEQ"):
            op = self.take()[0]
            right = self.term(bound)
            return ("eq", left, right) if op == "EQ" else ("not", ("eq", left, right))
        raise LogicError(f"'{name}' starts with a lower-case letter, so it reads as an individual, not a statement. "
                         f"Predicates start with a capital: {name[0].upper() + name[1:]}(...).", self.text)

    def args(self, bound):
        self.take("PUNCT", "(")
        out = [self.term(bound)]
        while self.peek("PUNCT", ","):
            self.take()
            out.append(self.term(bound))
        self.take("PUNCT", ")")
        return out

    def term(self, bound):
        return self.term_from(self.take("NAME")[1], bound)

    def term_from(self, name, bound):
        if name[0].isupper():
            raise LogicError(f"{name} is a predicate; individuals start with a lower-case letter.", self.text)
        if self.peek("PUNCT", "("):
            return ("fun", name, self.args(bound))
        return ("var", name) if name in bound else ("const", name)


def parse(text: str):
    if not (text or "").strip():
        raise LogicError("A formula is empty.")
    if len(text) > 2000:
        raise LogicError("Keep each formula under 2,000 characters.")
    return _Parser(text).parse()


def _signature(trees) -> tuple[dict, dict, set]:
    preds, funs, consts = {}, {}, set()

    def term(t):
        if t[0] == "const":
            consts.add(t[1])
        elif t[0] == "fun":
            if funs.setdefault(t[1], len(t[2])) != len(t[2]):
                raise LogicError(f"Function {t[1]} is used with {funs[t[1]]} and {len(t[2])} arguments.")
            for a in t[2]:
                term(a)

    def walk(f):
        k = f[0]
        if k == "pred":
            if preds.setdefault(f[1], len(f[2])) != len(f[2]):
                raise LogicError(f"{f[1]} is used with {preds[f[1]]} and with {len(f[2])} arguments; pick one.")
            for a in f[2]:
                term(a)
        elif k == "eq":
            term(f[1]); term(f[2])
        elif k == "not":
            walk(f[1])
        elif k in ("and", "or", "imp", "iff"):
            walk(f[1]); walk(f[2])
        elif k in ("forall", "exists"):
            walk(f[2])

    for t in trees:
        walk(t)
    return preds, funs, consts


class _Z3:
    def __init__(self, trees):
        import z3
        self.z3 = z3
        self.Thing = z3.DeclareSort("Thing")
        preds, funs, consts = _signature(trees)
        self.preds = {n: z3.Function(n, *([self.Thing] * a), z3.BoolSort()) if a else z3.Bool(n) for n, a in preds.items()}
        self.funs = {n: z3.Function(n, *([self.Thing] * a), self.Thing) for n, a in funs.items()}
        self.consts = {n: z3.Const(n, self.Thing) for n in consts}
        self.arity = preds

    def term(self, t, env):
        if t[0] == "var":
            return env[t[1]]
        if t[0] == "const":
            return self.consts[t[1]]
        return self.funs[t[1]](*[self.term(a, env) for a in t[2]])

    def f(self, t, env=None):
        z3, env = self.z3, env or {}
        k = t[0]
        if k == "true":
            return z3.BoolVal(True)
        if k == "false":
            return z3.BoolVal(False)
        if k == "pred":
            p = self.preds[t[1]]
            return p(*[self.term(a, env) for a in t[2]]) if t[2] else p
        if k == "eq":
            return self.term(t[1], env) == self.term(t[2], env)
        if k == "not":
            return z3.Not(self.f(t[1], env))
        if k == "and":
            return z3.And(self.f(t[1], env), self.f(t[2], env))
        if k == "or":
            return z3.Or(self.f(t[1], env), self.f(t[2], env))
        if k == "imp":
            return z3.Implies(self.f(t[1], env), self.f(t[2], env))
        if k == "iff":
            return self.f(t[1], env) == self.f(t[2], env)
        vs = [z3.Const(n, self.Thing) for n in t[1]]
        inner = self.f(t[2], {**env, **dict(zip(t[1], vs))})
        return z3.ForAll(vs, inner) if k == "forall" else z3.Exists(vs, inner)

    def describe(self, m) -> dict:
        """A countermodel in words: the things that exist, who is who, and what is true of them."""
        z3 = self.z3
        universe = list(m.get_universe(self.Thing) or [])
        names = {str(u): f"e{i + 1}" for i, u in enumerate(universe)}
        if not universe:
            universe = []
        ind = {c: names.get(str(m.eval(v, model_completion=True)), str(m.eval(v, model_completion=True)))
               for c, v in sorted(self.consts.items())}
        facts = []
        for n, a in sorted(self.arity.items()):
            p = self.preds[n]
            if a == 0:
                facts.append(f"{n} is {'true' if z3.is_true(m.eval(p, model_completion=True)) else 'false'}")
                continue
            if len(universe) ** a > 216:
                facts.append(f"{n}: too large to list")
                continue
            true = [args for args in itertools.product(universe, repeat=a)
                    if z3.is_true(m.eval(p(*args), model_completion=True))]
            label = lambda args: f"{n}(" + ", ".join(names[str(x)] for x in args) + ")"
            facts.append(", ".join(label(x) for x in true) if true else f"{n} holds of nothing")
        return {"things": [names[str(u)] for u in universe], "individuals": ind, "facts": facts}


def _solver(z, timeout_ms):
    s = z.z3.Solver()
    s.set("timeout", int(timeout_ms))
    return s


def check_argument(premises: list[str], conclusion: str, timeout_ms: int = 5000) -> dict:
    """Does the conclusion follow from the premises?"""
    if not premises:
        raise LogicError("Give at least one premise.")
    pt = [parse(p) for p in premises[:40]]
    ct = parse(conclusion)
    z = _Z3(pt + [ct])
    zp = [z.f(t) for t in pt]
    out = {"premises": premises, "conclusion": conclusion, "checker": f"Z3 {z.z3.get_version_string()}"}

    s = _solver(z, timeout_ms)
    for p in zp:
        s.add(p)
    r = s.check()
    if r == z.z3.unsat:
        out |= {"verdict": "premises_inconsistent", "explanation":
                "The premises contradict each other, so anything at all would follow. Fix the premises first."}
        return out

    s = _solver(z, timeout_ms)
    marks = [z.z3.Bool(f"__premise_{i + 1}") for i in range(len(zp))]
    for m, p in zip(marks, zp):
        s.add(z.z3.Implies(m, p))
    s.add(z.z3.Not(z.f(ct)))
    r = s.check(*marks)
    if r == z.z3.unsat:
        core = sorted(int(str(c).split("_")[-1]) for c in s.unsat_core())
        unused = [i + 1 for i in range(len(zp)) if i + 1 not in core]
        out |= {"verdict": "valid", "uses_premises": core, "unused_premises": unused,
                "explanation": "The conclusion follows: there is no situation where all the premises hold and it fails."
                + (f" Premise {', '.join(map(str, unused))} is not needed." if unused else "")}
    elif r == z.z3.sat:
        out |= {"verdict": "invalid", "countermodel": z.describe(s.model()),
                "explanation": "The conclusion does not follow. The countermodel is a situation where every premise "
                               "holds and the conclusion is false."}
    else:
        out |= {"verdict": "undecided", "explanation": f"The solver could not decide within {timeout_ms / 1000:g} s "
                f"({s.reason_unknown()}). Try fewer nested quantifiers, or split the argument into steps."}
    return out


def check_consistency(formulas: list[str], timeout_ms: int = 5000) -> dict:
    """Can all of these be true at once? If not, which ones clash."""
    if not formulas:
        raise LogicError("Give at least one formula.")
    ts = [parse(f) for f in formulas[:60]]
    z = _Z3(ts)
    s = _solver(z, timeout_ms)
    marks = [z.z3.Bool(f"__f_{i + 1}") for i in range(len(ts))]
    for m, t in zip(marks, ts):
        s.add(z.z3.Implies(m, z.f(t)))
    r = s.check(*marks)
    out = {"formulas": formulas, "checker": f"Z3 {z.z3.get_version_string()}"}
    if r == z.z3.sat:
        return out | {"verdict": "consistent", "example": z.describe(s.model()),
                      "explanation": "They can all be true together; the example is one such situation."}
    if r == z.z3.unsat:
        core = sorted(int(str(c).split("_")[-1]) for c in s.unsat_core())
        return out | {"verdict": "inconsistent", "clash": core,
                      "explanation": f"Formulas {', '.join(map(str, core))} cannot all be true at once."}
    return out | {"verdict": "undecided", "explanation": f"The solver could not decide ({s.reason_unknown()})."}
