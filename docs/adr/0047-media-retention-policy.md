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
app that holds a file lock in the App Group container when it is suspended, and the app has no background window long
enough to promise that a rewrite finishes.

## Decision
- The app, not the notification extension, sets the policy on each signed-in client: cache 1 GiB, file 100 MiB,
  30 days since last access, cleanup daily.
- Data and Storage offers 7, 30, 90 days or forever, kept per account in the app's preferences and removed at sign-out.
  Forever removes the age limit only; the two size limits stay.
- The app does not call `optimizeStores`.

## Consequences
**Good.** The media cache is bounded. Uploads that are still waiting are exempt: the send queue stores them outside the
policy until the server has them.

**Costly.** Removed media is downloaded again, and is lost if the server has deleted it. Files over 100 MiB are not
cached. The SDK keeps the policy in the media store, so the notification extension can run a cleanup that is due when it
reads media. The state and event cache databases are not compacted.

**Alternatives rejected.** Weekly `optimizeStores` in the background: not safe to suspend and not meant for production.
The SDK's default values: a 20 MiB file limit would download ordinary videos again on every opening.

## When to revisit
When the SDK supports `optimizeStores` for production, or device measurements show the limits or database growth are
wrong.
