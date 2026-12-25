---
type: ADR
title: "ADR 0045: Watch dependencies for advisories and upgrade within a deadline"
description: "Dependabot for actions and the Swift package, a separate watch of matrix-rust-sdk advisories, deadlines by severity and a quarterly SDK upgrade."
tags: [adr, security, dependencies, sdk]
status: draft
---
# ADR 0045: Watch dependencies for advisories and upgrade within a deadline

**Status:** Proposed, 2026-12-24 (#361). The owner accepted the points marked below on 2026-12-25; the others were not put
to the owner. If accepted it adds to ADR 0003 and ADR 0046, which stay: the pin remains
exact and an upgrade remains its own pull request. ADR 0015 and ADR 0043 are already superseded.

## Context
- The app has one Swift package dependency, `matrix-rust-components-swift`, pinned exactly. CI uses actions by major
  tag, some from third parties. On 2026-12-25 no `dependabot.yml` existed and nothing watched advisories.
- On 2026-12-17 matrix-rust-sdk published
  [advisories](https://github.com/matrix-org/matrix-rust-sdk/security/advisories), five of them critical. The pin of
  that day was affected, and nothing in the repository reported it. [ADR 0046](0046-pin-matrix-rust-components-swift-26-12-21.md)
  moved to a fixed release on 2026-12-24.
- Dependabot [supports Swift packages](https://docs.github.com/en/code-security/dependabot/ecosystems-supported-by-dependabot/supported-ecosystems-and-repositories).
  The SDK's advisories are filed against the Rust crates, not against the Swift package, and GitHub's advisory database
  listed none for the Swift package on 2026-12-24. A Dependabot alert therefore cannot be relied on for the SDK.
- GitHub advises [pinning actions to a full commit SHA](https://docs.github.com/en/actions/reference/security/secure-use).
- OWASP MASVS-CODE asks that the app use no components with known vulnerabilities.

## Decision
1. **Update proposals.** **Accepted by the owner, 2026-12-25:** dependency pull requests are automatic. **Built** in
   `.github/dependabot.yml`: Dependabot, weekly, for `github-actions` (one grouped pull request) and for `swift` in
   `Packages/MatrixData`. Actions are pinned by commit SHA (so far only in the advisory workflow).
   An SDK pull request is labelled `area:sdk` and is never merged automatically: it needs the server checks: sign-in,
   restore, extension decryption. The weekly rhythm, the SHA pinning and
   these limits were not put to the owner: they are **Proposed**, and the first two are built as proposed.
2. **Advisory watch.** **Accepted by the owner, 2026-12-25:** the SDK is checked for advisories daily. **Built** in
   `.github/workflows/sdk-advisories.yml` and `scripts/check-sdk-advisories.py`. It compares each advisory with the
   release named in `Packages/MatrixData/matrix-rust-sdk.json`, the newest matrix-rust-sdk release contained in the
   pinned commit, and keeps one issue per advisory that affects it. It reports every advisory that affects the pin, then fails
   when it cannot decide: among others when a range starts above that release, since the pinned commit can already hold
   that code, or when that file does not describe the pinned package. A fix that the pinned commit holds but no release contained in it does is
   still reported.
3. **Deadlines.** **Accepted by the owner, 2026-12-25:** severe holes are fixed in 7 days, others in 30. Counted from
   publication to a merged upgrade (the advisory issue names the date): 7 days for high and critical, 30 days for the rest. If no Swift release carries the
   fix in time, the issue records the exposure and the owner decides.
4. **Cadence.** **Accepted by the owner, 2026-12-25:** the SDK is updated at least every quarter. The latest release is
   also reviewed monthly (not put to the owner).
5. **Record.** Each pin's ADR names the matrix-rust-sdk commit and the crate versions it embeds.
6. **Flutter.** When an advisory also affects the Flutter app's extension, its team is told.

An SDK upgrade also updates `matrix-rust-sdk.json`.

## Options considered
| Question | Options and cost | Accepted 2026-12-25 |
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
