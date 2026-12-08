# Wave 2 — Launch restore + store privacy

Order: #374 → #328 → #317 (317 needs owner export key).

---

## #374 Restore without GET /versions

https://github.com/nqhhdev/twake-chat-ios/issues/374  
Est: S–M | Epic #308 | ADRs: 0005, 0009

### Goal
Sign-in: keep `slidingSyncVersionBuilder(.discoverNative)`. Restore (app + NSE): **no** discovery; use `Session.slidingSyncVersion`. Offline launch → cached chat list, not “Can't open your session”. NSE: `systemIsMemoryConstrained()` + short `requestConfig` (leave architecture to #293).

### READ
- `Packages/MatrixData/Sources/MatrixData/Proxies/ClientProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Mappers/UserSessionMapper.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/NotificationContentProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Repositories/MatrixAuthenticationRepository.swift`
- `TwakeChat/RootCoordinator.swift` (restoreFailed branch only)
- `Packages/Features/Authentication/Sources/Authentication/RestoreFailed/RestoreFailedScreen.swift`

### DO
- `build(_:mode:)` `.signIn | .restore(app|nse)` — **pure function** for builder flags, unit-tested.
- Map network `ClientBuildError` → `AuthenticationError.network`.
- Coordinator: `.network` on restore → open cache, not `.restoreFailed`.
- Session version `.none`: restore offline, re-discover in background once online, save.

### TEST
Unit: restore flags never `.discoverNative`; sign-in does.  
Coordinator fake: `.network` ≠ restoreFailed.  
Manual: airplane cold launch <1s cached list; capture shows no `/versions` before first sync.

### AC
- [ ] Builder-flag unit tests
- [ ] Stored native → restored native; nil → background discover once
- [ ] Network restore error does not logout/wipe store

---

## #328 Wipe decrypted attachment tmp

https://github.com/nqhhdev/twake-chat-ios/issues/328  
Est: S–M | Epic #309 | ADRs: 0005, 0007, 0039

### Goal
Decrypted E2EE files must not survive preview/share/save/sign-out.

### READ
- `Packages/MatrixData/Sources/MatrixData/Proxies/MediaProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Media/AttachmentMetadata.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/GifProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TwakeDriveProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Repositories/MatrixAuthenticationRepository.swift` (logout)
- `Packages/Features/Room/Sources/Room/RoomViewModel+MessageActions.swift`
- `Packages/Features/Room/Sources/Room/SaveToPhotos.swift`
- `Packages/Features/Room/Sources/Room/RoomContent.swift`

### DO
`TemporaryFiles` in **AppShared**: `tmp/<account-slot>/…`, `removeAll(for:)`. All writers use it. Delete on QuickLook/share dismiss, after Save to Photos, at account sign-out, launch sweep >24h + unknown slots (injected clock).

### TEST
Helper paths; `removeAll` isolation; launch sweep with fake clock. VM: close preview deletes file.

### AC
- [ ] Unit tests above
- [ ] Manual: 3 encrypted attachments then sign-out → container `tmp` has no decrypted files

---

## #317 PrivacyInfo + export key

https://github.com/nqhhdev/twake-chat-ios/issues/317  
Est: S | Epic #310 | ADRs: 0009; owner for `ITSAppUsesNonExemptEncryption`

### READ
- `TwakeChat/Info.plist`
- NSE + share extension Info.plist / target membership
- Grep required-reason APIs: UserDefaults, file timestamp, Disk space, Active Keyboard (see issue). Files already named: `Accounts.swift`, `AttachmentMetadata.swift`, `TwakeDriveProxy.swift`, `AppLock.swift`, `ChatDisplayDefaults.swift`, `CommonSettingsLanguage.swift`

### DO
Add `PrivacyInfo.xcprivacy` to **app, NSE, share**. `NSPrivacyTracking=false`. Reasons for APIs used. Collected types: user id; **no message content**.  
CI: `scripts/check-privacy-manifest.sh` (grep new API symbols vs manifest), fixture tests, hook into `ci.yml`.  
Export key: **wait for owner**; if unknown, ship manifests first, key in follow-up.

### AC
- [ ] Archive privacy report lists 3 targets
- [ ] CI check on fixtures
- [ ] TestFlight: no ITMS-91053 (needs upload)

### BLOCKED
Export-compliance boolean; crash-data types until #96 ADR.
