---
type: ADR
title: "ADR 0045: Watch dependencies for advisories and upgrade within a deadline"
description: "Dependabot for actions and the Swift package, a separate watch of matrix-rust-sdk advisories, deadlines by severity and a quarterly SDK upgrade."
tags: [adr, security, dependencies, sdk]
status: draft
---
# ADR 0045: Watch dependencies for advisories and upgrade within a deadline

**Status:** Proposed, 2026-12-24 (#361). If accepted it adds to ADR 0003 and ADR 0043, which stay: the pin remains
exact and an upgrade remains its own pull request. ADR 0015 is already superseded by ADR 0043.

## Context
- The app has one Swift package dependency, `matrix-rust-components-swift`, pinned exactly. CI uses actions by major
  tag, some from third parties. No `dependabot.yml` exists and nothing watches advisories.
- On 2026-12-17 matrix-rust-sdk published
  [advisories](https://github.com/matrix-org/matrix-rust-sdk/security/advisories), five of them critical, fixed in
  0.20.1. The pin of ADR 0043 (26.11.23) embeds 0.19.1 and is affected.
  [Release 26.12.21](https://github.com/matrix-org/matrix-rust-components-swift/releases/tag/26.12.21) embeds 0.21.0.
- Dependabot [supports Swift packages](https://docs.github.com/en/code-security/dependabot/ecosystems-supported-by-dependabot/supported-ecosystems-and-repositories).
  The SDK's advisories are filed against the Rust crates, not against the Swift package, and GitHub's advisory database
  listed none for the Swift package on 2026-12-24. A Dependabot alert therefore cannot be relied on for the SDK.
- GitHub advises [pinning actions to a full commit SHA](https://docs.github.com/en/actions/reference/security/secure-use).
- OWASP MASVS-CODE asks that the app use no components with known vulnerabilities.

## Decision
1. **Update proposals.** Dependabot, weekly, for `github-actions` and for `swift` in `Packages/MatrixData`. Actions are
   pinned by commit SHA. An SDK pull request is labelled `area:sdk` and is never merged automatically: it needs the
   checks ADR 0043 names (sign-in, restore, extension decryption).
2. **Advisory watch.** A scheduled workflow reads matrix-rust-sdk's security advisories daily and opens an issue for
   each new one, with the pinned crate version.
3. **Deadlines**, from publication to a merged upgrade: 7 days for high and critical, 30 days for the rest. If no
   Swift release carries the fix in time, the issue records the exposure and the owner decides.
4. **Cadence.** The latest SDK release is reviewed monthly and the pin moves at least once a quarter.
5. **Record.** Each pin's ADR names the matrix-rust-sdk commit and the crate versions it embeds.
6. **Flutter.** When an advisory also affects the Flutter app's extension, its team is told.

The Dependabot file and the workflow come in a later change, after acceptance.

## Options the owner is choosing between
| Question | Options and cost | Recommendation |
|---|---|---|
| Who proposes updates | Dependabot: a few pull requests a week. By hand: no setup, and it is what failed. | Dependabot |
| Who watches SDK advisories | A scheduled workflow: small script to keep. A person each week: no code, easy to forget. | Workflow |
| Deadline | 7 and 30 days: interrupts other work. 30 and 90 days: longer exposure. None: no commitment. | 7 and 30 |
| Cadence | Quarterly at least: regular FFI breakage to absorb. Only when needed: large jumps under time pressure. | Quarterly |

## Consequences
**Good.** A published fix is seen within a day and has a date. **Costly.** Upgrades of the SDK often rename FFI calls,
and each needs the server checks. **Alternatives rejected.** A version range: an upgrade would arrive unreviewed
(ADR 0003). Dependabot alone: it does not see the crates inside the SDK binary.

## When to revisit
When matrix-rust-components-swift publishes advisories of its own, or a second binary dependency is added.
