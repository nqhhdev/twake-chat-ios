# Wave 4 — Push / NSE

After #374 (restore flags) and #339 (receipts). Epic #308/#309. ADR 0009: **no message content in logs/payloads**.

---

## #316 Dismiss stale notifications

https://github.com/nqhhdev/twake-chat-ios/issues/316  
Est: M

### READ
- `TwakeChatNSE/NotificationService.swift`
- `TwakeChat/PushNotifications.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/NotificationContentProxy.swift`
- Domain: `Packages/Domain/Sources/Domain/Repositories/NotificationActionRepository.swift`

### DO
1. Redaction / delete for event id → remove delivered notification with that thread/event identifier.
2. Room read on another device (receipt / unread 0) → remove all notifications for that room id.
3. Identifier scheme must be stable: `roomId` + `eventId` (do not use body text).

Out of scope: redesign NSE client (#293).

### TEST
Fake UNUserNotificationCenter: deliver 2 ids; redact one → 1 left; mark room read → 0 for that room. No content in log assertions.

Needs-device: delete message on B → A lock screen notification gone.

---

## #293 NSE memory (24 MB)

https://github.com/nqhhdev/twake-chat-ios/issues/293  
Est: M | After #374 flags landed

### READ
- `Packages/MatrixData/Sources/MatrixData/MatrixPlatform.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/ClientProxy.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/NotificationContentProxy.swift`
- `TwakeChatNSE/NotificationService.swift`

### DO
Reuse one restored client per account-slot for the NSE process lifetime (static/cache + StoreLock). Do not build a full client per push. Keep memory-constrained + short timeout from #374. If SDK allows notification-only client, use it; **do not** copy Element X.

### TEST
Two sequential pushes same account → `build`/restore called once (seam counter). Second account → second client. Memory: Instruments on device if possible; otherwise document.

### AC
- [ ] Client reuse unit/seam test
- [ ] Burst of 10 pushes same room does not spawn 10 clients
- [ ] Decrypt still works (needs-device)
