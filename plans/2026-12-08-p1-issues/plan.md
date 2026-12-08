---
title: "P1 issues build/fix plan"
description: "Count, sequence, and sealed packs for 40 open P1 GitHub issues"
status: pending
priority: P1
effort: 8–12 weeks (serial); ~5–7 weeks with 2 parallel streams
issue: 308
branch: nqhhdev/plan-p1-issues
tags: [bugfix, feature, security, performance, calls, docs]
created: 2026-12-08
---

# P1 issues — build/fix plan

**Count (open, label `P1`, repo `nqhhdev/twake-chat-ios`, 2026-12-08): 40**

| Kind | Count | Numbers |
|------|------:|---------|
| Epics (track only, no code) | 4 | #307 #308 #309 #310 |
| Implement / fix | 27 | see waves below |
| Owner / legal / entitlement | 5 | #100 #101 #270 #304 #317-export |
| Verify-only | 2 | #116 #120 |
| Mixed (device + ADR) | 2 | #96 #301 |

Close epics when children close. Do not spawn a session per epic.

## Constraints (every ticket)

- ADR 0003/0005/0006: SDK only in MatrixData; Domain has no SwiftUI/SDK.
- ADR 0004: `@MainActor @Observable` view models; views hold no logic.
- ADR 0016: no port from Flutter/Element.
- ADR 0025: no comments in Swift.
- ADR 0027 + `.okf/workflows/test.md`: behaviour change ⇒ test; `scripts/test.sh`.
- ADR 0002: no `#available` outside DesignSystem.

## Parallel streams (token + merge)

| Stream | Waves | Conflict zone |
|--------|-------|----------------|
| A MatrixData/app | 2→6 | `ClientProxy`, `TimelineProxy*` |
| B Calls | 7 | `CallCenter`, `CallKitReporter`, `TwakeChat/PushNotifications.swift` |
| C Owner | 0 | docs only |

**Do not run A and #352 together.** Run #352 as a freeze (no other MatrixData PRs).

## Waves (execution order)

| Wave | Phase file | Tickets | Why this order |
|------|------------|---------|----------------|
| 0 | [phase-00](./phase-00-owner-verify.md) | #101 #100 #304 #301 #116 #120 #96 | Unblock legal/ADR; verification |
| 1 | [phase-01](./phase-01-sdk-cve.md) | **#352** | CVE window; isolated PR |
| 2 | [phase-02](./phase-02-launch-privacy.md) | #374 #317 #328 | Launch/offline + store compliance |
| 3 | [phase-03](./phase-03-messaging.md) | #312 #313 #339 #366 #325 | User-visible correctness |
| 4 | [phase-04](./phase-04-push-nse.md) | #316 #293 | After #374 builder flags |
| 5 | [phase-05](./phase-05-perf-memory.md) | #285 #286 #362 #288 #290 #335 | After timeline mappers stable |
| 6 | [phase-06](./phase-06-calls.md) | #302 then #264–#267 then #271 #275 #272 #269 #270 | DI first |
| 7 | [phase-07](./phase-07-ci-preview.md) | #300 #132 | Isolated |

## Suggested first 10 engineering PRs

1. #352 SDK CVE  
2. #374 restore without `/versions`  
3. #328 decrypted tmp cleanup  
4. #317 PrivacyInfo (+ owner export key)  
5. #339 live read receipts  
6. #312 send queues on reconnect  
7. #313 encryption send failures  
8. #325 room-list paging  
9. #366 account-data RMW  
10. #300 E2E CI hang  

Then #316, #285→#286→#362, media memory, NSE, calls.

## Sub-session

Read [PROTOCOL.md](./PROTOCOL.md). One ticket per session. Packs below are the only source of AC/files.

## Out of this P1 set

P2/P3 children of epics (#287, #289, meetings #255…). Do not pull them in.
