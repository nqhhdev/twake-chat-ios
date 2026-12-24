---
type: ADR
title: "ADR 0046: Pin matrix-rust-components-swift at exactly 26.12.21"
description: "The SDK package is pinned to 26.12.21, the first release with the six matrix-rust-sdk advisories of 2026-12-17 fixed."
tags: [adr, matrix, sdk, security]
status: draft
---
# ADR 0046: Pin matrix-rust-components-swift at exactly 26.12.21

**Status:** Proposed.

## Context
matrix-rust-sdk published six advisories on 2026-12-17 (five critical, one medium), all fixed in 0.20.1:
GHSA-45gv-27rj-p9hg, GHSA-847h-2gmw-xp5h, GHSA-5wm5-prvm-whmh, GHSA-88h7-52fr-r3r8, GHSA-f7mj-mq4w-h54w and
GHSA-pmx6-3xfv-mh87. [ADR 0043](0043-pin-matrix-rust-components-swift-26-11-23.md) pinned `26.11.23`, which embeds
0.19.1; `26.12.07` embeds 0.20.0. No Swift release is built from 0.20.1. The first one with the fixes is `26.12.21`
(package revision `5a3e95005de722c2b23b718c4d573ec121a7df8a`, matrix-rust-sdk `9d1a09c7`, 232 commits after 0.20.1).

## Decision
- `matrix-rust-components-swift` is pinned at exactly `26.12.21`.
- This ADR supersedes ADR 0043. ADR 0003 is unchanged.

## Consequences
**Good.** The app and the NSE load a binary with the six fixes.

**Changed behaviour.**
- An invite has no timestamp of its own, so an invitation in the search rows, the only rows that showed its time, shows
  none. The SDK places it in the list.
- The first launch of the app rewrites each SQLite database once for incremental auto-vacuum. The notification
  extension, which is memory constrained, does not.
- A recovery key that restores no private cross-signing key no longer marks the server's identity as verified.

**Costly.** The event cache schema moves from 20 to 21, so going back to `26.11.23` on an upgraded store is not
supported. Going back means reverting the pin, then signing out or reinstalling, and keys that are not in the backup are
lost. **Alternatives rejected.** Staying on `26.11.23`: five critical advisories. Building the SDK from the
`0.20.1` tag: we would ship our own binary.

## When to revisit
When a later release is needed for an API or a newer advisory.
