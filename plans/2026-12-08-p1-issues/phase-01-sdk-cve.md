# Wave 1 — #352 SDK CVE upgrade (own PR, freeze MatrixData)

https://github.com/nqhhdev/twake-chat-ios/issues/352
Epic: #309  
Est: M–L  
ADRs: 0003, 0006, 0015, 0027, 0020

## Goal

Pin `matrix-rust-components-swift` to a release whose embedded `matrix-rust-sdk` includes crypto/ui ≥ 0.16.1 (prefer latest 26.11.x for 0.19.0). Fixes CVE-2026-45056 (Olm sender spoof) and CVE-2026-45057 (unencrypted edit of encrypted message).

## READ only

- `Packages/MatrixData/Package.swift`
- `Packages/MatrixData/Package.resolved`
- `docs/adr/0015-pin-matrix-rust-components-swift-26-04-01.md`
- After resolve: compile errors **only** under `Packages/MatrixData` (ADR 0003). Fix API renames there. Do not “clean up” Features.

## DO

1. Bump `exact:` version; `swift package resolve --package-path Packages/MatrixData`.
2. Fix MatrixData compile. No feature work.
3. Amend ADR 0015: new pin, CVE reason, revisit rule unchanged.
4. Note GHSA-45pr-7vv7-f64m (low) if 0.19.0 included.

## DO NOT

- Touch Features/Room, CallCenter, PrivacyInfo.
- Copy Element X ClientFactory.
- Combine with #374 (same `ClientProxy.swift` — land #352 first **or** stack #374 after this PR merges).

## TEST

```
scripts/check-architecture.sh
scripts/test.sh
```

Staging if secrets present: SSO + NSE decrypt + recovery (#120). Needs-device: NSE decrypts one push.

## AC

- [ ] `Package.resolved` version embeds sdk with both CVE fixes (commit noted in PR).
- [ ] Unit/UI tests green; architecture check: SDK import only MatrixData, `exact:`.
- [ ] ADR 0015 amended.

## After merge

All later packs: **grep** APIs; ignore `18914cd` line numbers.
