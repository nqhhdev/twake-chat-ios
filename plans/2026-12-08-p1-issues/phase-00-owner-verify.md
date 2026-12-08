# Wave 0 — Owner / verify (little or no product code)

https://github.com/nqhhdev/twake-chat-ios/issues/101
https://github.com/nqhhdev/twake-chat-ios/issues/100
https://github.com/nqhhdev/twake-chat-ios/issues/304
https://github.com/nqhhdev/twake-chat-ios/issues/301
https://github.com/nqhhdev/twake-chat-ios/issues/116
https://github.com/nqhhdev/twake-chat-ios/issues/120
https://github.com/nqhhdev/twake-chat-ios/issues/96

ADRs: 0012, 0016, 0023, 0038, 0013–0042 index, 0020, 0010.

---

## #101 Settle licence (ADR 0016) — OWNER

READ: `docs/adr/0016-source-licence-and-reuse-rule.md`

DO: Do not write Swift. Prepare a 1-page decision: (A) keep clean-room forever (B) allow reading Flutter as oracle only (C) allow port after licence. Wait for owner. Then set ADR status.

AC: ADR 0016 Accepted with one reuse rule.

BLOCKED: legal/owner.

---

## #100 Feature-gap sign-off (ADR 0012 vs 0023) — OWNER

READ: `docs/adr/0012-reuse-flutter-bundle-identifier.md` `docs/adr/0023-features-from-web-client-ux-from-best-messengers.md` `.okf/backlog/parity-matrix.md`

DO: Table: feature | iOS state | accept-gap? | ship-blocker? Owner ticks. Patch ADRs with the signed list. Blocks App Store (#310).

AC: Signed-off gap list linked from ADR 0012.

---

## #304 Amend ADR 0038 — OWNER + S docs

READ: `docs/adr/0038-in-app-calls-with-element-call-widget.md` `TwakeChat/Info.plist`

FACTS already known (do not re-research):
- iOS 18+ system PiP for WKWebView does **not** need a special entitlement; #269 is code+QA.
- Ring exists (#222); lock-screen ring still needs NSE filtering entitlement (#270).

DO: Correct those facts. Add owner decisions D1–D8 from issue #304/#307 (voice-only, Recents/Siri, Meet in-app, call history, etc.). Do not implement features here.

AC: ADR 0038 amended; D1–D8 recorded as decided or deferred.

---

## #301 Promote Proposed ADRs — OWNER batches

READ: `docs/adr/index.md` only + one ADR per batch.

DO: Split PRs: (1) status consistency script `scripts/check-adr-status.sh` matching frontmatter vs index (2) owner review 0013–0022 (3) 0023–0032 (4) 0033–0042. Code already depends on many; do not rewrite product code to match drafts.

AC: Each Accepted/Proposed matches index; CI check fails on drift.

TEST: fixture trees like `scripts/tests/check_architecture_test.sh`.

---

## #116 Verify UTD re-decrypt — VERIFY then maybe fix

READ (grep, do not load Room tree):
- `Packages/MatrixData` for `retryDecryption`
- `Packages/Features/Room` for UTD / `UndecryptableReason`

VERIFY:
1. Is `Timeline.retryDecryption` called?
2. Does SDK auto-retry on room-key?
3. After NSE stored keys, cold app shows decrypted?

If missing: add `retryDecryption` when to-device keys / recovery complete; unit test with fake timeline. If SDK already retries: close with evidence.

TEST: `scripts/test.sh` + staging if keys need two clients (ADR 0020).

---

## #120 Verify ToM recovery words — VERIFY (staging)

READ: `Packages/MatrixData/Sources/MatrixData/Proxies/TomRecoveryVault.swift` `Packages/Domain/Sources/Domain/Repositories/RecoveryVault.swift` ADR 0024, 0020.

DO: Fetch `words` for a Flutter-created staging account; call `Encryption.recover(recoveryKey:)`. If not base58 recovery key, document conversion; do not guess.

AC: recover() succeeds OR conversion spec written on #81/#120.

---

## #96 a11y + Instruments + crash ADR — SPLIT

Code a11y: later, after main flows stable. This wave: **ADR only** for crash reporting + analytics consent (blocks #317 collected-data types).

READ: ADR 0010. Do not copy web analytics.

AC this wave: ADR drafted (tool, PII, consent, no message content in payloads — ADR 0009). VoiceOver/Instruments stay a follow-up PR.
