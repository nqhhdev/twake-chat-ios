---
type: ADR
title: "ADR 0048: One app file may check for iOS 26 to keep a big send going"
description: "TwakeChat/SystemContinuedTasks.swift alone may check the iOS version, to give a big send a continued processing task; ending that task never changes the send."
tags: [adr, ios, ios-26, background]
status: draft
---
# ADR 0048: One app file may check for iOS 26 to keep a big send going

**Status:** Accepted by the project owner, 2026-12-25: the feature and its iOS 26 exception, which amends ADR 0002.
Proposed: the 10 MiB limit, the one task per account, and what Cancel in the system view does.

## Context
The background time iOS 18 gives after the app leaves the screen is about 30 s, too short for a large video. iOS 26
offers `BGContinuedProcessingTask` for work the person has just started, with progress shown by the system. It needs
`import BackgroundTasks` and a version check, and ADR 0002 allows version checks only in `DesignSystem`, which imports
only SwiftUI. No entitlement or paid account is needed; only background GPU use needs one.

The system gives the task one `expirationHandler` and no reason: a person pressing Cancel in the system view and the
system taking the time back look the same. The SDK send queue can delete a queued event or retry it, but cannot mark one
as not sent and keep it.

## Decision
Accepted:

- Exactly one app file, `TwakeChat/SystemContinuedTasks.swift`, may check for iOS 26. `scripts/check-architecture.sh`
  allows that path and no other.
- It hides the system behind `ContinuedTaskScheduling`. Everything else is version free and tested with a fake.

Proposed:

- A task starts only for a send of a photo, video or file of 10 MiB or more that the person makes while the app is in
  the foreground. Each account has at most one task, which covers every such send in flight and ends when nothing is
  left to send. A refused request changes nothing. The task reports failure when one of its sends was not made or is
  held back by a failure.
- When the task ends early, for whatever reason, only the task ends. Cancel in the system view ends the background time,
  not the send: the send goes on as on iOS 18. The system view says so in its subtitle.

## Consequences
**Good.** A large upload keeps going after the app leaves the screen. No send is lost or cancelled by a guess.
**Costly.** Cancel in the system view does not stop the send; the person deletes the message in the chat, or cancels the
compression, as before. iOS 18 and 26 now differ outside `DesignSystem` in one file.
**Alternatives rejected.** Cancelling the send on every early end: a system expiry would delete what the person wanted
sent. Telling the two apart by whether progress moved: a guess. Keeping the message as not sent: needs a second
persistent store beside the SDK send queue.

## When to revisit
When iOS tells why a continued processing task ended, or the SDK can hold a queued event back.
