# Wave 6 — Calls (P1 subset of epic #307)

**#302 first** (DI + tests). Then correctness: #267 #265 #264 #266. Then parity: #271 #275 #272 #269. **#270 blocked** on Apple entitlement.

Clean-room (ADR 0016). ADR 0038; wait for #304 facts (PiP = no extra entitlement on iOS 18+).

Needs-device tickets: do unit tests in session; device QA in the report, do not block merge of logic if fakes cover AC.

---

## #302 Inject CallCenter / CallKitReporter

https://github.com/nqhhdev/twake-chat-ios/issues/302  
Est: M | **Blocks the rest**

### READ
- `Packages/Features/Room/Sources/Room/CallCenter.swift`
- `Packages/Features/Room/Sources/Room/CallKitReporter.swift`
- `Packages/Features/Room/Sources/Room/RoomCallViewModel.swift`
- `Packages/Features/Room/Sources/Room/RoomCalls.swift`
- `TwakeChat/Accounts.swift` (composition)

### DO
Kill singletons. Inject CallKit facade + clock. Wire in `Accounts` / composition root. Add tests: report incoming, answer, fail, push path — **no** `Task.sleep` for CallKit.

### AC
CallKit/answer/push tests exist and pass. Production behaviour unchanged.

---

## #267 CallCenter races

https://github.com/nqhhdev/twake-chat-ios/issues/267  
Est: M | After #302

### READ
`CallCenter.swift` `RoomCallViewModel.swift` `TwakeChat/Accounts.swift` (account switch end-call)

### DO
Serialize start (one in-flight). Hangup token/generation so late hangup cannot end the next call. Account switch: `await end` not fire-and-forget.

### TEST
Reentrant start → one driver. Hangup-then-start → second call stays. Switch account → first ended, second intact.

---

## #265 Dedupe ring / stable handle / clock skew

https://github.com/nqhhdev/twake-chat-ios/issues/265  
Est: S–M

### READ
- `Packages/Domain/Sources/Domain/Models/CallRing.swift`
- `Packages/Features/Room/Sources/Room/CallKitReporter.swift`
- `TwakeChat/PushNotifications.swift` (ring branch)

### DO
Dedupe by event/room id. CallKit handle = roomId (stable), display name separate. Lifetime: `sender_ts + lifetime` vs **server/event ts**, not trusting only skewed device clock; clamp MSC4075 90s.

### TEST
Same ring twice → one CX. Handle == roomId. Skewed now() still accepts valid event ts.

---

## #264 Multi-account rings

https://github.com/nqhhdev/twake-chat-ios/issues/264  
Est: M | ADR 0039

### READ
- `Packages/AppShared/Sources/AppShared/Accounts.swift`
- `TwakeChat/Accounts.swift` `TwakeChat/AppComposition.swift` `TwakeChat/ChatShell.swift`
- `Packages/MatrixData/Sources/MatrixData/Proxies/ElementCallProxy.swift`
- `TwakeChatNSE/NotificationService.swift`

### DO
Availability must not stick `false` from one offline launch. Decline must target the ringing account slot, not the visible one. NSE: restore the account in the push, not “current”.

### TEST
Two accounts: offline launch A does not disable B rings. Decline B while viewing A → B declined, A silent.

---

## #266 Audio session vs voice messages

https://github.com/nqhhdev/twake-chat-ios/issues/266  
Est: M | Before #275

### READ
`CallKitReporter.swift` `Packages/Features/Room/Sources/Room/Players.swift`

### DO
Single audio-session owner. During call, voice playback must not set `.playback` that kills mic. CallKit `didActivate` owns session; app must not activate earlier. Pause/stop voice when call starts.

### TEST
Fake session: start call during playback → playback stops, category playAndRecord. No activate before CallKit callback.

---

## #271 Stop ringing (MSC4075 / MSC4310)

https://github.com/nqhhdev/twake-chat-ios/issues/271  
Est: M | After #265

### READ
`CallKitReporter.swift` `ElementCallProxy.swift` (membership / decline events)

### DO
End CX ring on: remote answer, remote decline (MSC4310), caller hangup, 1:1 callee decline elsewhere. Spike: if pinned SDK lacks decline events, document and listen membership instead — **after #352** this may exist.

### TEST
Fake events → `CXEndCall`. Timeout still ends ring.

---

## #275 System mute + routes

https://github.com/nqhhdev/twake-chat-ios/issues/275  
Est: M | After #266

### READ
`CallKitReporter.swift` `ElementCallProxy.swift` (`controlledAudioDevices`)

### DO
Honor CallKit mute; map to widget mute. Audio routes: speaker/earpiece/Bluetooth via CallKit + widget API. Do not fight AVAudioSession from SwiftUI.

### TEST
Mute from CX → widget mute called. Route change seam.

Needs-device: AirPods / Control Center.

---

## #272 Call history in timeline + list

https://github.com/nqhhdev/twake-chat-ios/issues/272  
Est: M–L | After #304 D for copy

### READ
- `Packages/MatrixData/Sources/MatrixData/Mappers/CallEvents.swift`
- `Packages/MatrixData/Sources/MatrixData/Mappers/TimelineItemMapper.swift`
- `NotificationContentProxy.swift` (call push mapping)
- Chat list preview mapping (grep `RoomSummary` call fields — open that one file)

### DO
Map started/ended/missed/declined. Duration on ended. Join while live. Chat list subtitle for live/missed. No Element source.

### TEST
Mapper fixtures for each type. List row shows missed.

---

## #269 System PiP

https://github.com/nqhhdev/twake-chat-ios/issues/269  
Est: L (spike S)

### READ
`Packages/Features/Room/Sources/Room/RoomCalls.swift` `TwakeChat/Info.plist`

### DO
Spike first: WKWebView + AVKit PiP on iOS 18 without entitlement. Then: PiP on leave app; restore on return; audio continues. If spike fails, stop and report — do not add entitlements.

Needs-device required for AC.

---

## #270 Lock-screen ring — BLOCKED

https://github.com/nqhhdev/twake-chat-ios/issues/270  
Code path exists (#222). **Owner requests NSE filtering entitlement from Apple.** Session: confirm `PushNotifications.swift` / NSE already reports CX; add tests only; do not fake entitlement.

AC: entitlement + device ring when locked. Until then keep issue open.
