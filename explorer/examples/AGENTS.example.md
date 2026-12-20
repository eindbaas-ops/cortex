# Example: referencing an approved Explorer specification from a consuming repository

Copy the section below into the consuming repository's own AGENTS.md by hand. Explorer never writes
to another repository's instructions.

## Approved specification

- Work only within the approved scope in `specs/FEAT-001-baseline-v1.json`
  (`explorer.approved-spec/v1`, baseline v1, SHA-256 `567385db86b299c1d00e3879bd7c4aa7c6db8659d8e6d1fe0145f1e6d9447bea`).
  Verify the hash before you start: `shasum -a 256 specs/FEAT-001-baseline-v1.json`.
- `permitted_scope.in_scope` is what you may build; `permitted_scope.excluded` and `omissions` are out of scope.
- Every requirement ID (`REQ-…`) and acceptance criterion ID (`AC-…`) is stable. Name tests after them and
  report results as `explorer.evidence/v1` so they can be imported against this baseline.
- Items in `unresolved_questions` are open. Do not decide them; ask.
- `target.base_revision` is `null` because the base revision was not verified. Confirm the base with the owner.
- An approved design is not authority to execute. Work starts only through the AUTARCH engineering request
  queue and the Paperclip lifecycle.
