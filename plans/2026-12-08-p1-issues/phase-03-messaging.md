# Wave 3 — Messaging correctness

Order: #339 → #312 → #313 → #325 → #366  
#312/#313 both touch send-state mapping — **do not BATCH**; #313 builds on Domain `SendState`.

ADRs: 0004, 0005, 0006.

---

## #339 Live read receipts

https://github.com/nqhhdev/twake-chat-ios/issues/339  
Est: S–M | Blocks #316

### READ
- `Packages/Features/Room/Sources/Room/RoomViewModel.swift` (mark read on appear)
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy.swift` (`markAsRead`)
- `Packages/MatrixData/Sources/MatrixData/Proxies/RoomListProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/NotificationActionProxy.swift`

### DO
Mark read: newest visible + app `scenePhase == .active`; debounce ~1s on incoming while at bottom; again on disappear. **No** receipts when scrolled up. Threads: pass thread id. Proxy: `.read` / `.readPrivate` (#343 later), move fully-read, clear MSC2867 flag.

### TEST
Fake repo + clock: 3 messages → one `markAsRead`; scrolled up → none; inactive → none. Flagged-unread room → flag cleared.

### AC
Two devices: A open at bottom, B sends 5 → A badge/list 0; B sees receipt on last within 2s.

---

## #312 Re-enable send queues

https://github.com/nqhhdev/twake-chat-ios/issues/312  
Est: M

### READ
- `Packages/MatrixData/Sources/MatrixData/Proxies/ClientProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+Messages.swift`
- `Packages/MatrixData/Sources/MatrixData/Mappers/TimelineItemMapper.swift` (send state)
- `Packages/Features/ChatList/Sources/ChatList/Connectivity.swift`

### DO
`SendQueueSupervisor` in MatrixData: `subscribeToSendQueueStatus`; on recoverable error record queues-off; when injected `AsyncStream<Bool>` network true → `enableAllSendQueues(true)` once + backoff (`any Clock<Duration>`). Foreground + queues off → re-enable. Domain: `SendState.failed` + `isRecoverable` → UI “Waiting for network”, not tap-to-retry.

Out of scope: encryption wedges (#313), background media upload.

### TEST
Fake listener + fake network: recoverable then up → enable once. Unrecoverable → no enable. Foreground → enable. Strings EN/FR/VI.

---

## #313 Encryption send failure UX

https://github.com/nqhhdev/twake-chat-ios/issues/313  
Est: M | After #312

### READ
- `Packages/MatrixData/Sources/MatrixData/Mappers/TimelineItemMapper.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/TimelineProxy+Messages.swift`
- `Packages/Features/Room/Sources/Room/MessageRow.swift`
- Existing verification navigation in Features (open that file only when wiring “Verify this device”)

### DO
Domain `SendFailure`: `.network` `.identityChanged` `.insecureDevices` `.verifyThisDevice` `.invalidMedia` `.server`. Map `QueueWedgeError`. Tap failed → sheet: Resend anyway / Send to unverified / Verify this device / Delete. `TimelineProxy.resolve(transactionId:action:)` via stored `SendHandle`.

### TEST
Mapper table for every wedge case. VM: each action hits right repo method.

---

## #325 Room list paging past 200

https://github.com/nqhhdev/twake-chat-ios/issues/325  
Est: M | ADRs: 0005, 0036

### READ
- `Packages/MatrixData/Sources/MatrixData/Proxies/RoomListProxy.swift`
- `Packages/Domain/Sources/Domain/Repositories/RoomListRepository.swift`
- `Packages/Features/ChatList/Sources/ChatList/ChatListViewModel.swift`
- `TwakeChat/ChatShell.swift` (room open by id)

### DO
Call SDK `addOnePage()` until `isAtLastPage` (or equivalent after #352). Trigger: end of list, search miss, open room not in loaded page, space filter empty. Keep 200 page size unless SDK docs say otherwise.

### TEST
Fake list: 450 rooms → 3 pages loaded on scroll-to-end. Open id on page 3 succeeds. Search finds room 400.

---

## #366 Account-data lost updates

https://github.com/nqhhdev/twake-chat-ios/issues/366  
Est: M

### READ
- `Packages/MatrixData/Sources/MatrixData/Proxies/SavedMessagesProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/FoldersProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/ThreadPrefsProxy.swift`
- `Packages/Features/Room/Sources/Room/RoomViewModel+MessageActions.swift` (save)

### DO
Do not read-modify-write from stale local snapshot. Serialize writes per type (one in-flight + queued latest). After PUT, wait for account-data echo or merge by version if SDK exposes it. Two rapid saves must not drop the second.

### TEST
Fake store: write A then B before echo of A → server ends with B, not A. Folders + thread prefs same helper if possible (DRY one `AccountDataDocumentStore`).
