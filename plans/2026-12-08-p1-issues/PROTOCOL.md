# Sub-session protocol (token budget)

Copy this into every child session. Do not re-fetch GitHub. Do not read `.okf/` except ADRs listed in the ticket pack.

## Prompt template

```
Worktree: /Users/huy.nguyenquang/orca/workspaces/twake-chat-ios/sandperch
Read ONLY:
- plans/2026-12-08-p1-issues/PROTOCOL.md
- plans/2026-12-08-p1-issues/plan.md (Phases table + Constraints, skip ticket list)
- the one phase file named in this message
- READ files in that ticket pack

Implement ticket #NNNN only (unless BATCH says two).
Do not browse issues.github.com. AC is in the pack.
Do not port code from twake-on-matrix / element-ios / Element X (ADR 0016).
No comments in Swift (ADR 0025). No SDK types outside MatrixData (ADR 0006).
View models @MainActor @Observable (ADR 0004).
When done: run the pack's TEST command, tick AC, stop. Do not start the next ticket.
```

## Hard rules

- One PR per ticket unless the pack says `BATCH WITH`.
- After #352 (SDK bump), **re-grep** symbols; issue `file:line` is `main@18914cd` and will be wrong.
- Do not open the whole `Packages/Features/Room` tree. Open listed files.
- Tests: fake SDK / injected clock / AsyncStream. No `sleep` in tests.
- `scripts/test.sh` before claiming done (or the narrower TEST in the pack if the change cannot affect other packages).
- Owner-blocked tickets: write the decision list, do not invent legal/entitlement answers.

## Do not read (waste)

`.okf/` full tree, `docs/adr/` except listed, other phase files, agent transcripts, Flutter/Element sources, GitHub issue JSON.

## Done report (max 12 lines)

`#id` | files changed | tests run + result | AC unmet | follow-up
