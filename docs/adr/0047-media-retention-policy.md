---
type: ADR
title: "ADR 0047: Limit the media cache with the SDK retention policy and do not call optimizeStores"
description: "The app sets a retention policy on each client, lets each account choose how long media is kept, and leaves database compaction alone."
tags: [adr, storage, sdk]
status: draft
---
# ADR 0047: Limit the media cache with the SDK retention policy and do not call optimizeStores

**Status:** Proposed - 2026-12-25

## Context
The SDK's media store starts with an empty policy and stores no default: until the app sets one, nothing is ever
removed (read in matrix-rust-sdk `9d1a09c`, the source of matrix-rust-components-swift 26.12.21). The SDK's own default
type (400 MiB, 20 MiB per file, 60 days) applies only when a client sets it.

`Client.optimizeStores` rewrites the state, event cache and media databases with `VACUUM INTO` and a file swap. The same
SDK source marks it "DO NOT use in production". The media cleanup already runs an incremental vacuum after it removes
files. `Client.clearCaches` deletes the three databases, so there is nothing to compact after Clear Cache. iOS stops an
app that holds a file lock in the App Group container when it is suspended (`0xdead10cc`). The app's only background
time is the task `AppLifecycle` holds while sync winds down (a 20 s grace period, then the pause), iOS sets its limit and
can expire it, and a `VACUUM INTO` cannot be stopped halfway, so the app cannot promise that a rewrite finishes first.

## Decision
- The app, not the notification extension, sets the policy on each signed-in client: cache 1 GiB, file 100 MiB,
  30 days since last access, cleanup daily.
- Data and Storage offers 7, 30, 90 days or forever, kept per account in the app's preferences and removed at sign-out.
  Forever removes the age limit only; the two size limits stay.
- The app does not call `optimizeStores`.

## Consequences
**Good.** The media cache is bounded. Uploads that are still waiting are exempt: the send queue stores them outside the
policy until the server has them.

**Costly.** The 30-day default also applies to media already on the phone: the first cleanup removes what was not opened
for 30 days, and what the server no longer has is then gone. Removed media is otherwise downloaded again. Files over
100 MiB are not cached. The SDK keeps the policy in the media store, so the notification extension can run a cleanup that is due when it
reads media. The state and event cache databases are not compacted.

**Open risks, to watch on a device.** The notification extension may run a due cleanup and be suspended while it holds
the store lock, so `0xdead10cc` is not excluded. During a first large cleanup, media reads may fail for a short time.

**Alternatives rejected.** Weekly `optimizeStores` in the background: not safe to suspend and not meant for production.
The SDK's default values: a 20 MiB file limit would download ordinary videos again on every opening.

## When to revisit
When the SDK supports `optimizeStores` for production, or device measurements show the limits or database growth are
wrong.
