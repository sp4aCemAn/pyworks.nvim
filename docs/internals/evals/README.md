# pyworks.nvim — Evaluation reports

Dated, append-only graded reviews of the codebase. The **findings
ledger** in each report is the triage queue for follow-up sessions:
when an item is fixed it gets its own AGENTS.md history entry (with
tests), and the ledger row is struck — never drive-by fixed.

## Conventions

- Per-file grades: **1-10, higher = better in every category**.
- Categories: **Maintainability, Security, Cleanliness, Complexity**.
  Complexity grades how well complexity is *controlled* (small
  functions, shallow nesting, hard parts isolated), not how much of
  it exists — hard domains done cleanly score high.
- Architecture: **0-10**, judged on layering, responsibility
  placement, coupling, state management, doctrine adherence.
- Every finding carries `file:line` and a `status:` (open → fixed).
- Reports never modify code; they only record.

## Reports

| Date       | Report                                   | Verdict                                            |
| ---------- | ---------------------------------------- | -------------------------------------------------- |
| 2026-12-08 | [Full code eval](2026-12-08-code-eval.md) | ≈7.3/10 overall · Architecture 7/10 · 37 findings open (2 HIGH) |
