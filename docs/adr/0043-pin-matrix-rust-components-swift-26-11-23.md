---
type: ADR
title: "ADR 0043: Pin matrix-rust-components-swift at exactly 26.11.23"
description: "The SDK package is pinned to 26.11.23 so the embedded crypto crate includes the CVE-2026-45056 and CVE-2026-45057 fixes."
tags: [adr, matrix, sdk]
status: draft
---
# ADR 0043: Pin matrix-rust-components-swift at exactly 26.11.23

**Status:** Superseded by [ADR 0046](0046-pin-matrix-rust-components-swift-26-12-21.md).

## Context
[ADR 0015](0015-pin-matrix-rust-components-swift-26-04-01.md) pinned `matrix-rust-components-swift` at `26.04.01`, matching the Flutter app's extension. That tag predates `matrix-sdk-crypto` 0.16.1 / 0.17.0, which fix CVE-2026-45056 (Olm sender spoof via `sender_device_keys`) and CVE-2026-45057 (unencrypted edit treated as the latest event). The Swift package's latest 26.11.x tag is `26.11.23` (package revision `73da84886b8858695e579b6d50d5c845704dc11f`, matrix-rust-sdk `f4a94ad6`). [ADR 0003](0003-matrix-rust-sdk.md) already says an upgrade is its own change and stays exact-pinned.

Crypto 0.19.0 (in this pin) also includes GHSA-45pr-7vv7-f64m, a low-severity panic in identity-based encrypt.

## Decision
- `matrix-rust-components-swift` is pinned at exactly `26.11.23`.
- This ADR supersedes ADR 0015's version choice. ADR 0003 is unchanged: only `Packages/MatrixData` imports the package; the next upgrade is its own pull request.
- API names and signatures are read from this pin, not from Element X `main`.

## Consequences
**Good.** Both CVEs are in the binary the app and the NSE load. **Costly.** FFI names may differ from 26.04.01; MatrixData absorbs the rename. Twake servers must still be checked with this pin (staging login, restore, NSE decrypt). **Alternatives rejected.** Staying on 26.04.01: known CVEs. Jumping past 26.11.23: no later 26.11.x tag existed when this was written.

## When to revisit
When a later `matrix-rust-components-swift` tag is needed for an API or a newer advisory; that upgrade is its own pull request (ADR 0003).
