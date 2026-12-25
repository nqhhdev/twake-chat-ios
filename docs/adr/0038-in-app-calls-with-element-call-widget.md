---
type: ADR
title: "ADR 0038: Make calls in the app with the Element Call widget, offered only on a server with a LiveKit token service"
description: "Proposed: in-app calls run Element Call in a web view driven by the SDK's widget driver, as Element X does; they appear only when the well-known names a LiveKit token service (livekit_service_url), otherwise the Meet link of #92 stays. CallKit reports the call; ringing an incoming call in the background is left for later."
tags: [adr, calls, matrixrtc, livekit, element-call, callkit]
status: draft
---
# ADR 0038: Make calls in the app with the Element Call widget, offered only on a server with a LiveKit token service

**Status:** Proposed, 2026-11-25 (#191, parity epic #112). Decided without the owner, on the owner's standing direction
of 2026-11-25 to carry on without asking; the owner reviews it afterwards.

## Context
The web client calls in the app (`twake-space-chat` `DECISION.md` D25, D30, D106): MatrixRTC membership
(`org.matrix.msc3401.call.member`, MSC3401), LiveKit media, a token service named in the homeserver's
`.well-known/matrix/client` (`org.matrix.msc4143.rtc_foci`, `livekit_service_url`, MSC4195 `/sfu/get`), media
encrypted per participant in an encrypted room, and a ring (`org.matrix.msc4075.rtc.notification`, MSC4075). This is
the protocol Element Call speaks. iOS had the Meet link and call events only ([ADR 0026](0026-matrix-first-client-server-features.md), #92).

The pinned SDK 26.04.01 ([ADR 0015](0015-pin-matrix-rust-components-swift-26-04-01.md)) exposes what Element X iOS
uses to embed Element Call: `newVirtualElementCallWidget` (properties and config: intent, encryption, notification
type), `generateWebviewUrl`, `makeWidgetDriver` (a driver that runs against a `Room` and a handle that passes
widget-API messages), `getElementCallRequiredPermissions`, and on `Room` `hasActiveRoomCall`,
`activeRoomCallParticipants` and `declineCall`; `RoomInfo` carries `hasRoomCall` and `activeRoomCallParticipants`.
It has no native LiveKit client.

The well-knowns on 2026-11-25: `linagora.com` lists a `livekit` focus with `livekit_service_url`
(`https://matrix-rtc.linagora.com`, the side service of web D387) and `livekit_base_url` (Meet). `stg.lin-saas.com`
and `twake.app` list only `livekit_base_url` (Meet), which is not a token service. None serves
`.well-known/element/element.json`.

## Decision
- **Element Call in a web view, driven by the SDK.** A call opens Element Call in a `WKWebView` full screen. The SDK's
  widget driver runs against the room with the capabilities `getElementCallRequiredPermissions` gives; a script
  injected at document start forwards the widget's `postMessage` traffic to the app, and the app posts the driver's
  answers back. No LiveKit SDK is added. Code: `MatrixData/Proxies/ElementCallProxy.swift`,
  `MatrixData/Discovery/ElementCallDiscovery.swift`, `Room/RoomCallViewModel.swift`, `Room/RoomCalls.swift`,
  `Room/CallKitReporter.swift`.
- **Offered only with a token service.** The call button and the active-call banner appear only when the account's
  well-known has a `livekit` focus with an `https` `livekit_service_url`. A focus with only `livekit_base_url` (Meet)
  keeps today's Meet link button (#92). On a plain Synapse with no `rtc_foci`, neither appears; call events from other
  clients still show in the timeline. This narrows ADR 0026's "a `livekit` focus" to the key Element Call reads.
- **Where Element Call comes from.** First `call.widget_url` in the server's `.well-known/element/element.json`, the
  key Element Web and Element X read; otherwise the build setting `TWAKE_ELEMENT_CALL_URL` (Info.plist
  `ElementCallURL`), `https://call.element.io` in Debug and Release. Only the web app's code comes from there: the
  widget parameters go in the URL fragment, which is not sent to that server, and the media goes to the focus of the
  user's own homeserver.
- **The call.** The header button reads "Start call" with no call in the room and "Join call" while one is active; a
  banner above the timeline shows a call in progress with its participant count and Join. Element Call is told the
  room kind (`startCall`/`joinExisting`, or the `…Dm` intents in a direct chat), encryption per participant in an
  encrypted room and none otherwise, its app-bar header, no screen sharing (a web view on iOS cannot share the
  screen), and to ring the room when it starts a call (`NotificationType.ring`), as web D-m rings every member. A
  member whose power level forbids `org.matrix.msc3401.call.member` is told "You may not join a call in this chat",
  as the web says.
- **CallKit.** The call is reported to CallKit as an outgoing video call (system call indicator, audio session in
  `videoChat` mode for a video call and `voiceChat` for a voice ring, ended from the lock screen or Control Center).
  Mute from the system (`CXSetMutedCallAction`) is sent to Element Call as `io.element.device_mute`, and a mute in the
  widget is reported back to CallKit, so the lock screen and the call stay in step. The output route (speaker,
  earpiece, or Bluetooth) is chosen through CallKit and `AVRoutePickerView`, not from SwiftUI. A voice call starts
  without forcing the speaker; a video call starts on the speaker. Hold stays refused, since the widget has no hold. The app
  declares the `audio` background mode so the call's sound continues when the app goes to the background.
- **The call outlives the room (#223).** The call is held by `Room/CallCenter.swift`, not by the room's screen, and
  shown by `CallOverlay` above every screen of the account (`TwakeChat/Accounts.swift`). The chevron minimizes it to a
  120 × 180 pt floating window at the bottom trailing corner, with the same web view, so the call goes on while the
  user browses other chats; a tap on the window, or "Return to call" on the room's banner, brings it back full screen.
  Starting a call in another room asks before it ends the first one; switching accounts ends the call before the previous account's screen is retired.
- **Ringing an incoming call (#222).** A ring is the MSC4075 event `org.matrix.msc4075.rtc.notification` with
  `notification_type: ring` (`MessageLikeEventContent.rtcNotification` in the SDK). The push gateway, the pusher and
  the payload do not change (ADR 0009, ADR 0017): the ring arrives as the usual alert push, and the Notification
  Service Extension decrypts it like any message. No VoIP push is sent by any server.
  - The extension turns it into a `CallRing` (room, event, room name, voice or video, expiry, account) when the ring
    has not expired (and expires within 90 s) and the account's server offers calls: the app records, per account,
    whether its well-known has a token service (`AccountCallAvailability`, the App Group's `UserDefaults`). It asks
    again for every signed-in account at launch and when the app returns to the foreground, including accounts that
    are not on screen. A discovery that fails (the device is offline) leaves the stored value unchanged: available,
    unavailable, or not yet known. A missing suite fails instead of writing to `UserDefaults.standard`, which the
    extension cannot read. A server without a token service never rings; the push shows as "Incoming video call".
  - The extension hands the ring to the app with `CXProvider.reportNewIncomingVoIPPushPayload` (iOS 14.5, Apple's
    "Sending end-to-end encrypted VoIP calls", the path Element X takes) and shows nothing. The app, started or woken
    in the background, receives it in `PKPushRegistry`'s `didReceiveIncomingPushWith` (PushKit registered for
    `.voIP`, the `voip` background mode; the VoIP token is never sent anywhere) and reports it to CallKit at once;
    a payload it cannot read is reported and ended, as PushKit requires.
  - That call needs the `com.apple.developer.usernotifications.filtering` entitlement on the extension, which Apple
    grants on request (the "Notification Service Extension Filtering Entitlement Request" form). Until the owner has
    it, the call fails and the extension shows the push with the ring attached: the app rings through CallKit when it
    is in the foreground (`willPresent`), and a tap on the notification while it still rings answers it. The
    entitlement is not in `TwakeChatNSE.entitlements` yet: a key the provisioning profile lacks breaks every signed
    build. Owner's direction of 2026-11-25: « Pls auto and auto no need human review, I will review it after 100% func
    works well »; applying to Apple is the owner's step.
  - Answer: the app switches to the ring's account, opens the room and joins the call (`CallCenter.pendingJoinRoomId`,
    joined with `CallIntent.join`), and the CallKit call it answered becomes the call's (`CallIdentities`), so the
    system shows one call. A call not joined within 30 s is ended. Decline: `Room.declineCall` with the ring's event
    (MSC4310), on the account on screen; a ring of another account: see the amendment on several
    accounts (#264). An unanswered ring stops at its
    expiry (`.unanswered`). While the app is running it also stops at once with `.remoteEnded` when the caller hangs
    up (the room call was active, then is not) or an MSC4075 stop-ring arrives: a withdrawn `m.rtc.invite` or
    `m.rtc.notification` (empty content, or only a sticky key), or a notification whose `lifetime` is 0. A locked or
    suspended app is not syncing, so that ring still stops only at expiry (#271). The lock-screen check is a device task.
  - **One call per ring, stable handle (#265).** `CXHandle` names account and room (`.generic`, see the amendment on Recents); `localizedCallerName` is the
    room name, incoming and outgoing. The event id is reserved before `reportNewIncomingCall` and kept (64, then the
    oldest) until ten minutes after receipt, including after answer, decline or expiry, so the same ring is not
    reported twice. The time it keeps ringing is `RingLifetime`: the remaining lifetime at receipt, clamped to 90 s,
    measured on a monotonic clock. A device clock five minutes fast still rings for that remaining lifetime. A
    PushKit push for a ring already handled is reported and ended at once with that room name and
    `.answeredElsewhere` or `.remoteEnded`.
- **Leaving.** Hanging up in Element Call (`im.vector.hangup` or `io.element.close`), the red Leave button, or ending
  from CallKit closes the call and stops the driver. Element Call leaves the call itself through a delayed event,
  so a closed app is removed from the call by the server.

## Consequences
**Good.** Calls interoperate with the web and Element on the same MatrixRTC and LiveKit stack, with media encrypted
end to end in encrypted rooms, and without a native media stack in the app. The SDK already pinned does all the
Matrix work. Servers without a token service see nothing new.
**Costly.** Element Call is loaded from a web server at each call; until Twake hosts its own and announces it in
`element.json`, that is `call.element.io`. Outside the app the call goes on as sound only: there is no picture in picture yet (below). The web's Meet extras on a call (recording, captions, transcription, D30) are not offered.
**Alternatives rejected.** A native LiveKit client (`client-sdk-swift`): a second media stack, and the MatrixRTC
membership, key sharing and ring would be written in the app instead of by Element Call and the SDK. Shipping
Element Call's embedded build inside the app: Element Call is AGPL-3.0, which [ADR 0016](0016-source-licence-and-reuse-rule.md)
has not settled. Keeping the Meet link only: no interoperable call with the web.

## Left for later
1. **Ringing a locked or closed device** waits for the filtering entitlement (above): the code is built, the
   entitlement key is added once Apple grants it. The rest of #222 is built.
2. **Picture in picture** outside the app (#223). Keeping the call while browsing other chats is built (above); system
   picture in picture is not. It needs `AVPictureInPictureController` with an
   `AVPictureInPictureVideoCallViewController` content source and the call's web view moved into it while picture in
   picture runs, as Element X does, and, on an iPhone, the `com.apple.developer.avfoundation.multitasking-camera-access`
   entitlement for the camera to keep running in the background. Neither can be checked on the simulator, which has no
   camera; it is a device task.
3. Twake hosting Element Call and announcing it in `.well-known/element/element.json`.
4. The Meet features of D30 (recording, captions, transcription) on an unencrypted call.
5. Trying a call between iOS and the web on `linagora.com`; the simulator has no camera.

## Out of scope
- **Screen sharing.** A `WKWebView` on iOS cannot capture the screen for a web page, and sharing it from the app
  would need a ReplayKit broadcast extension feeding a native LiveKit track, which this ADR rejects. Element Call is
  told to hide it.

## Amendment, 2026-12-24: Meet in the call window (Proposed, #278)
Decided without the owner, on the owner's request that calls work on every server as in the web and Flutter clients.

**How the backend is found.** Both reads use the `.well-known/matrix/client` of the account's own server name; no host
is built into the app. A `livekit` focus with `livekit_service_url` is the token service of Element Call (as
`twake-on-matrix` D15). `livekit_base_url` alone is the Meet base URL, and the service URL is no longer taken as one
(as `twake-on-matrix` D3 and D15): on `linagora.com`, which names both, Meet links are on `meet.linagora.com`.
Without a `livekit_base_url`, `app.twake.chat.meet.base_url` is the Meet base URL, as `twake-space-chat` reads it. A
server with neither shows no call button. A read that fails (no answer, a status other than 200 or 404, a body that
is not a JSON object) is not kept: the next one asks again.

**Meet in the call window.** This replaces "keeps today's Meet link button" for what a tap does: the button and the
call card of a Meet link on the account's Meet server open it in the call window (minimize, CallKit, history), not in
Safari. It also applies to such a card on a server that has Element Call.
- Camera and microphone are granted only to the origin of the account's Meet base URL.
- While the window shows Meet, a link the user taps to another origin, and a new window to another origin, open in
  Safari. Redirects stay in the window, and so do the links and new windows of the pages Meet redirected to, so that
  signing in can return to the call.
- Each account has its own persistent web data store, named from its user id, so the Meet session is kept between
  calls and never shared between accounts. It is deleted when the account signs out. Signing out ends the call.
- A page that fails to load or is refused (status 400 or more) shows an error with Retry and "Open in Safari". "Open in
  Safari" is also offered while the window is away from Meet. It opens the link and ends the call in the app.
- The call ends on Leave, on CallKit's end, when the page closes itself, or when it moves to another page of Meet.
- A system mute mutes the web view's microphone. While it is muted the call window says so and offers Unmute, which
  asks CallKit to unmute and unmutes the page only when CallKit does; nothing is shown when the capture state is not `muted`.
- Of the links that are not web pages, only `mailto:` and `tel:` open outside, after a tap or a
  script click that WebKit reports as a tap; the others are dropped.

**Consequences.** The user signs in to Meet once in the app, apart from Safari. An "open Meet calls in the browser" setting is not
built. Not read, as neither client reads it: MSC4143's `/rtc/transports` endpoint.

## Amendment, 2026-12-24: calls with several accounts (Proposed, #264)
Decided without the owner, under the owner's standing direction of 2026-11-25. It replaces "a ring of another account
is only dismissed", which the app had already changed to switching to that account and declining there.

- **Availability.** It is `available`, `unavailable` or `unknown`. The app asks the `.well-known` of every signed-in
  account each time it becomes active, without opening their sessions. No answer, a status other than 200 or 404, or a
  body that cannot be read is `unknown`, and `unknown` never overwrites a stored value. Nothing stored means the
  account rings.
- **Shared defaults.** A missing App Group suite stops a Debug build. A Release build reads and writes nothing in its
  place: it never uses the app's own defaults, which the extension cannot read.
- **Decline for an account that is not on screen.** The app restores that account's session in a second, short-lived
  client with the store lock (`lockHolderName: "decline"`, ADR 0007) and bounded requests, sends
  `org.matrix.msc4310.rtc.decline` directly (not through the send queue, so it is on the server before the client is
  released), and releases it. The account on screen and its call stay. Declines of one account run one after the
  other, and showing that account waits for them.
- **A ring of an account that is not on screen is not watched.** Watching needs that account's sync running for as
  long as the ring, up to 90 s. It stops at its expiry. Before recording it as missed, the app reads the ring, the
  room state and the ring's relations from the server with the stored token; answered or declined by the user
  elsewhere records nothing. Without an answer from the server (offline, expired token) it is recorded as missed.

## Amendment, 2026-12-24: ending the widget driver (Proposed, #294)

The SDK's `WidgetDriver.run` ignores task cancellation and returns only when it fails to hand a message to its widget,
which happens once the handle is released. A pending `recv` keeps the handle alive, so without more each ended call
keeps its driver, handle, room and client. At the end of a call the app therefore wakes the pending `recv`
(`supported_api_versions`), asks the driver for an OpenID token (`get_openid`) and releases the handle: delivering the
token fails and ends the driver. The token is not used. Check this again when the SDK is updated; a test with the real
driver covers it.

A retired account's client is closed only once its send queue is empty and no call decline is under way, or after
30 s, inside a background task; switching back to it, a decline from another account or a sign-out closes it first
(#295).

## Amendment, 2026-12-25: calls in Recents (Proposed, #274)

- **Handle.** `twake:<account>/<room>`, with `%` and `/` inside each part percent-encoded. It replaces the bare room
  id, so it is unique across accounts. A call started from Recents or a suggestion is checked before it is placed: the
  account is signed in on this device, the room is joined, calls are available. Anything else in a handle is ignored.
- **Donated calls.** Each call started here (outgoing or answered) is donated as an `INStartCallIntent` with the
  room's name and the handle, grouped by room. Leaving the room and signing out delete the donations. A room left
  while the app is not running keeps them. Siri by voice is not offered: the app has no Siri entitlement.
- **Setting.** Settings > Notifications > "Show calls in Recents", on by default. Off: later calls are not listed
  and not donated, and every donation of the app is deleted, message suggestions included (they come back by use). A
  change during a call or a ring applies when it ends.
- **What iCloud gets.** With the setting on, iOS syncs Recents through iCloud: the room name, the handle (the Matrix
  ids of the account and the room), the time and the duration. Entries already there stay when it is turned off.

## When to revisit
When the SDK gains a native call API, when Twake hosts Element Call, or when the push work above is planned.
