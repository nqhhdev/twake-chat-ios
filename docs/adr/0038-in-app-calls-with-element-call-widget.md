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
Of this file, the owner has accepted only the decisions D1 to D8 of the last amendment (2026-12-25).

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

## Amendment, 2026-12-24: corrections and calls roadmap decisions D1 to D8 (#304)
The owner accepted D1 to D8 on 2026-12-25. Each keeps the options that were considered, then the decision and what is
not built yet. The rest of this ADR was not put to the owner and stays Proposed.

### Corrections to the text above
- **Camera in picture in picture.** "Left for later" item 2 says an iPhone needs
  `com.apple.developer.avfoundation.multitasking-camera-access`. It does not: Apple documents
  [`isMultitaskingCameraAccessSupported`](https://developer.apple.com/documentation/avfoundation/avcapturesession/ismultitaskingcameraaccesssupported)
  as true when the app links against iOS 18 or later and declares the `voip` background mode, which this app does.
  What is open is whether the camera that WebKit opens for Element Call keeps running in picture in picture: the capture
  session belongs to WebKit, and no Apple documentation confirming either answer was found. It stays a device check.
- **The ring as it is now.** Built (#222, #265), with the filtering entitlement still not in the extension. Since #271
  (#435), while the app process runs, a ring also stops when the user joins or declines on another device, and an
  outgoing one-to-one ring that is declined shows "Declined" and closes. The watched session is synced under a
  background assertion for that. This replaces "A locked or suspended app is not syncing" above: the limit is a
  suspended or killed process, which sees nothing until it runs again. A ring of an account that is not on screen is
  still not watched (amendment on several accounts).
- **Built since this ADR was written:** system mute, the system audio route picker, a local list of past calls (#272),
  calls in the system's Recents, and Meet in the call window.

### D1: Where Element Call is served from
Today: the server's `element.json` if it has one, otherwise `https://call.element.io`.

| Option | Cost |
|---|---|
| A. Keep the fallback | None. A third party serves the code that holds the call's media keys. |
| B. Twake hosts Element Call and announces it in `element.json` | Server work and upkeep. No app change. |
| C. Ship Element Call's build in the app | Element Call is [AGPL-3.0 or a commercial licence](https://github.com/element-hq/element-call#-copyright--license) (ADR 0016, #101). Bigger app; a fix needs a release. |

**Accepted by the owner, 2026-12-25:** B, Twake hosts Element Call itself.
**Not built:** no Twake deployment is announced. The app already reads the key and still falls back to
`call.element.io`.

### D2: Calls in the timeline
When this was asked, the list of past calls was kept on the device only. In the timeline, call membership events show as "left the
call" and the SDK's ring notification item is not shown.

| Option | Cost |
|---|---|
| A. Keep it so | None. No shared history; the membership rows do not say what happened. |
| B. Show the ring item ("started a call", declined, Join) and hide membership rows | A small change in the mapper and timeline, with tests. |

**Accepted by the owner, 2026-12-25:** B, the timeline shows a call as started, declined, with Join, and the
"left the call" lines are hidden. **Built** (#272):
- A ring is one row, "started a call", with the voice or video icon when the ring names it. "Join" shows only while
  the call is live, calls are available, the chat is not archived and no call runs in the app. It uses the banner's
  call start path.
- Live comes from the room's call state, as the banner does, not from the ring item: the SDK does not add members
  to a ring that arrived before the memberships. Only the newest ring of the room can be live, and no row or banner
  stays live past the membership expiry.
- That ring belongs to the call when it is not older, by more than 60 s, than the earliest membership seen while the
  call ran. If the chat was opened in the middle of a call, a ring younger than a membership's life (4 h) counts too,
  so a recent ring can show as live for a later call that nobody rang for.
- Declined shows for the user's own decline, and for the other side's only on the user's own ring in a direct chat.
- Rings at most 10 s apart are one row, which keeps a decline of either.
- The chat list names the last ring "Voice call", "Video call" or "Call", and "Call in progress" while the room has
  a call, without a request per row.
- Not shown, because the events do not prove it: "Ended", the length and "Missed". A call nobody rang for has no
  row; the banner and the chat list mark still show it.

### D3: Ring stop rules and background limits
Built as described above. A suspended app rings until the ring expires (90 s at most).

| Option | Cost |
|---|---|
| A. Accept the limits | A ring handled elsewhere can go on for up to 90 s. |
| B. Have a server send a push that stops the ring | Server work outside this app. |

MSC4310 is closed and folded into
[MSC4075](https://github.com/matrix-org/matrix-spec-proposals/pull/4075). Its text now says an ignored invite "will
remain active until either the user accepts or declines the invite on another device or its `lifetime` has elapsed",
and it defines default push rules for invites only, none for declines. It renames the events to `m.rtc.invite` and
`m.rtc.decline`; the unstable names the app uses stay.

**Accepted by the owner, 2026-12-25:** A, a sleeping phone may ring up to 90 s after the call was answered
elsewhere. Nothing to build; the two-device check of #271 is still to be run.

### D4: Voice calls
The pinned SDK (26.12.21) has `startCallDmVoice` and `joinExistingDmVoice`, and no voice intent for a room that is not
a direct chat. When this was asked, the app passed only video intents to Element Call.

| Option | Cost |
|---|---|
| A. Video only | None. An incoming voice ring rings as voice but joins with the video intent. |
| B. A voice call button and voice join, in direct chats | App change and tests; no SDK upgrade needed for it (#276). |

**Accepted by the owner, 2026-12-25:** B, voice calls in direct chats. **Built** (#503).

### D5: System mute and audio routing
System mute is passed to the widget both ways. The app sets `controlledAudioDevices` and offers the system route picker.

| Option | Cost |
|---|---|
| A. Keep the system picker | None. Behaviour with Bluetooth and CarPlay still to be checked on a device. |
| B. The app lists devices and drives Element Call | More code and a second source of truth for the route. |

**Accepted by the owner, 2026-12-25:** A, keep Apple's route picker. Nothing to build; the device check stays.

### D6: Calls in the system's Recents
Today `includesCallsInRecents` is true, with the room id as handle and the room name as caller name. Apple documents
only that the call [appears in Recents](https://developer.apple.com/documentation/callkit/cxproviderconfiguration/includescallsinrecents).
[Reporting from 2016](https://www.macworld.com/article/3142400/apple-saves-iphone-call-history-to-icloud-but-barely-mentions-it.html)
says Recents, including CallKit calls, sync through iCloud; current behaviour could not be confirmed in Apple's
documentation. The app does not handle `INStartCallIntent`, so it cannot start a call from a Recents row (#274).

| Option | Cost |
|---|---|
| A. Keep it on | Room names and call times enter the system's call history, and may sync to the user's iCloud. |
| B. Turn it off | No trace outside the app; no system history or redial. |
| C. A setting | Another setting, string set and test path. |

**Accepted by the owner, 2026-12-25:** A, calls stay in the iPhone's call history with the room name. **Built.**
Starting a call from that history (#274) was not part of the question and is not built.

### D7: Meet inside the app
Built as in the amendment "Meet in the call window" above (#278).

| Option | Cost |
|---|---|
| A. Keep it | The user signs in to Meet once more, inside the app. |
| B. Open Meet in Safari again | No minimized window, CallKit or history for Meet calls. |

**Accepted by the owner, 2026-12-25:** A, Twake Meet stays in the app. **Built** (#421, #512).

### D8: Token for the Meet extras on an Element Call call
Recording, captions and transcription are not built (#261). The LiveKit token is held inside the Element Call web view.

| Option | Cost |
|---|---|
| A. The app asks the call's token service for its own token, with an OpenID token of the same user and device | A small client. That Meet accepts such a token is not verified: the first step is a spike. |
| B. Read the token out of the widget | A script that depends on Element Call's internals and can break at any of its releases. |
| C. Do not offer the extras | None. Less than the web client. |

**Accepted by the owner, 2026-12-25:** A, try a token of the app's own to get Meet recording and captions.
**Not built** (#261), and that Meet accepts such a token is still to be tried. Transcription was not named in the
question.
