import Domain
import Foundation
import MatrixRustSDK

public actor ElementCallProxy: RoomCallRepository {
  private let clientProxy: @Sendable () async -> ClientProxy?
  private let discovery: ElementCallDiscovery
  private let fallbackURL: URL?
  private let clientId: String
  private let background: any BackgroundAssertions
  private let clock: any Clock<Duration>
  private var found: (userId: String, services: ElementCallDiscovery.Services)?
  private var hold = CallAvailabilityHold()
  private let account: @Sendable () async -> String?
  private(set) var watchedRooms: [String: Int] = [:]

  public init(
    authentication: MatrixAuthenticationRepository, fallbackURL: URL?, clientId: String,
    background: any BackgroundAssertions, clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.init(
      clientProxy: { await authentication.clientProxy }, fallbackURL: fallbackURL,
      clientId: clientId, background: background, clock: clock)
  }

  init(
    clientProxy: @escaping @Sendable () async -> ClientProxy?, fallbackURL: URL?, clientId: String,
    background: any BackgroundAssertions, clock: any Clock<Duration>,
    discovery: ElementCallDiscovery = ElementCallDiscovery(),
    account: (@Sendable () async -> String?)? = nil
  ) {
    self.account = account ?? { await clientProxy().flatMap { try? $0.userId } }
    self.clientProxy = clientProxy
    self.background = background
    self.clock = clock
    self.discovery = discovery
    self.fallbackURL = fallbackURL
    self.clientId = clientId
  }

  public func isAvailable() async -> Bool {
    await availability() == .available
  }

  public func availability() async -> CallAvailability {
    guard let userId = await account() else { return .unknown }
    let answer: CallAvailability =
      switch await services(forUserId: userId) {
      case .failed: .unknown
      case .absent: .unavailable
      case .value(let services): services.livekitService == nil ? .unavailable : .available
      }
    hold.keep(answer, for: userId, at: .now)
    return answer
  }

  public func passiveAvailability() async -> CallAvailability {
    if let userId = await account(), found?.userId != userId,
      let held = hold.answer(for: userId, at: .now)
    {
      return held
    }
    return await availability()
  }

  private static let readiness: Duration = .seconds(15)

  public func decline(roomId: String, notificationEventId: String) async {
    let finished = await background.begin("Decline call")
    await sendDecline(roomId: roomId, notificationEventId: notificationEventId)
    await finished()
  }

  private func sendDecline(roomId: String, notificationEventId: String) async {
    guard
      let client = await clock.whenReady(within: Self.readiness, clientProxy),
      let room = try? client.client.getRoom(roomId: roomId)
    else { return }
    client.beginWork()
    defer { client.endWork() }
    do {
      try await room.declineCall(rtcNotificationEventId: notificationEventId)
    } catch {
      DebugLog.failure("declineCall", error)
    }
  }

  public func callStates(roomId: String) async -> AsyncStream<RoomCallState> {
    guard let client = await clientProxy(), let room = try? client.client.getRoom(roomId: roomId)
    else { return AsyncStream { $0.finish() } }
    let (stream, continuation) = AsyncStream<RoomCallState>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    continuation.yield(
      RoomCallState(
        isActive: room.hasActiveRoomCall(), participants: room.activeRoomCallParticipants()))
    let handle = room.subscribeToRoomInfoUpdates(
      listener: CallInfoListener { state in continuation.yield(state) })
    continuation.onTermination = { _ in handle.cancel() }
    return stream
  }

  public func runningCallWindow(roomId: String) async -> RunningCallWindow? {
    guard let client = await clientProxy(), let room = try? client.client.getRoom(roomId: roomId)
    else { return nil }
    return RunningCallWindow(members: await Self.callMembers(of: room), now: Date())
  }

  public func runningCallIsVoice(roomId: String) async -> Bool? {
    guard let client = await clientProxy(), let room = try? client.client.getRoom(roomId: roomId),
      await room.isDirect()
    else { return nil }
    return RunningCallKind.isVoice(members: await Self.callMembers(of: room), now: Date())
  }

  public func participants(roomId: String, userIds: [String]) async -> [CallParticipant] {
    let room = await clientProxy().flatMap { try? $0.client.getRoom(roomId: roomId) }
    var people: [CallParticipant] = []
    for id in userIds {
      people.append(await Self.participant(id, in: room))
    }
    return people
  }

  private static func participant(_ id: String, in room: Room?) async -> CallParticipant {
    guard let room else { return CallParticipant(id: id, isResolved: false) }
    do {
      let name = try await room.memberDisplayName(userId: id)
      let avatar = try await room.memberAvatarUrl(userId: id)
      return CallParticipant(
        id: id, displayName: name, avatar: RoomSummaryMapper.avatar(avatar))
    } catch {
      DebugLog.failure("callParticipant", error)
      return CallParticipant(id: id, isResolved: false)
    }
  }

  public func incomingRingSignals(
    roomId: String, ringEventId: String
  ) async -> IncomingRingWatch {
    guard
      let client = await clock.whenReady(within: Self.readiness, clientProxy),
      let room = try? client.client.getRoom(roomId: roomId),
      let userId = try? client.userId, let deviceId = try? client.deviceId
    else {
      return IncomingRingWatch(signals: AsyncStream { $0.finish() }, stop: {})
    }
    let (stream, continuation) = AsyncStream<IncomingRingSignal>.makeStream()
    continuation.yield(
      .snapshot(
        RoomCallState(
          isActive: room.hasActiveRoomCall(), participants: room.activeRoomCallParticipants())))
    let (inputs, feed) = AsyncStream<RingInput>.makeStream()
    let info = room.subscribeToRoomInfoUpdates(
      listener: CallInfoListener {
        continuation.yield(.update($0))
        feed.yield(.membersChanged)
      })
    feed.yield(.membersChanged)
    let handles = Self.stopRingHandles(
      room: room, ringEventId: ringEventId, continuation: continuation)
    let ringEvent = RingObservation.updates(of: ringEventId, in: room, keeping: client)
    let forwarding = Task {
      for await update in ringEvent.updates { feed.yield(.ringEvent(update)) }
    }
    let judging = Task {
      var rule = OwnDeviceRingRule(userId: userId, deviceId: deviceId)
      for await input in inputs {
        switch input {
        case .membersChanged: rule.members = await Self.callMembers(of: room)
        case .ringEvent(let update):
          rule.ringSentAt = update.sentAt
          rule.declinedBy = update.declinedBy
        }
        guard !Task.isCancelled else { return }
        if let signal = rule.signal(now: Date()) {
          continuation.yield(signal)
          return
        }
      }
    }
    let subscribing = Task { await self.watch(roomId, with: client) }
    let cancelHandles: @Sendable () -> Void = {
      info.cancel()
      for handle in handles { handle.cancel() }
      ringEvent.task.cancel()
      forwarding.cancel()
      judging.cancel()
      feed.finish()
      Task {
        await subscribing.value
        await self.unwatch(roomId, with: client)
      }
    }
    continuation.onTermination = { _ in cancelHandles() }
    return IncomingRingWatch(signals: stream) { continuation.finish() }
  }

  private func watch(_ roomId: String, with client: ClientProxy) async {
    watchedRooms[roomId, default: 0] += 1
    await applyRoomSubscriptions(with: client)
  }

  private func unwatch(_ roomId: String, with client: ClientProxy) async {
    let remaining = (watchedRooms[roomId] ?? 0) - 1
    watchedRooms[roomId] = remaining > 0 ? remaining : nil
    await applyRoomSubscriptions(with: client)
  }

  private func applyRoomSubscriptions(with client: ClientProxy) async {
    do {
      try await client.startSync().setRoomSubscriptions(roomIds: Array(watchedRooms.keys))
    } catch {
      DebugLog.failure("ringRoomSubscription", error)
    }
  }

  private static func callMembers(of room: Room) async -> [CallMemberEvent] {
    let events = (try? await room.stateEvents(eventType: .callMember)) ?? []
    return events.compactMap { event in
      event.timestamp.map {
        CallMemberEvent(
          sender: event.sender, contentJSON: event.contentJson,
          sentAt: Date(timeIntervalSince1970: TimeInterval($0) / 1000))
      }
    }
  }

  private static func stopRingHandles(
    room: Room, ringEventId: String, continuation: AsyncStream<IncomingRingSignal>.Continuation
  ) -> [TaskHandle] {
    let names = [
      "m.rtc.notification", "org.matrix.msc4075.rtc.notification", "m.rtc.invite",
      "org.matrix.msc4075.rtc.invite",
    ]
    return names.map { name in
      room.subscribeToMessageLikeEvents(
        eventType: messageLikeEventTypeFromString(s: name),
        listener: RingStopListener(type: name, ringEventId: ringEventId) {
          continuation.yield(.stopRing)
        })
    }
  }

  public func open(roomId: String, intent: CallIntent, presentation: CallPresentation)
    async throws(RoomCallError) -> any CallWidgetSession
  {
    guard let client = await clientProxy() else { throw .notJoined }
    guard let base = await callURL(client) else { throw .unavailable }
    return try await session(
      roomId: roomId, intent: intent, presentation: presentation, client: client, base: base)
  }

  func session(
    roomId: String, intent: CallIntent, presentation: CallPresentation = CallPresentation(),
    client: ClientProxy, base: URL
  ) async throws(RoomCallError) -> ElementCallSession {
    guard let room = try? client.client.getRoom(roomId: roomId), room.membership() == .joined
    else { throw .notJoined }
    guard let userId = try? client.userId, let deviceId = try? client.deviceId else {
      throw .notJoined
    }
    let powerLevels = try? await room.getPowerLevels()
    if let powerLevels, !powerLevels.canOwnUserSendState(stateEvent: .callMember) {
      throw .notAllowed
    }
    let isDirect = await room.isDirect()
    let isEncrypted = await room.isEncrypted()
    let widgetId = UUID().uuidString
    let props = VirtualElementCallWidgetProperties(
      elementCallUrl: base.absoluteString, widgetId: widgetId, parentUrl: nil,
      fontScale: presentation.fontScale, font: nil,
      encryption: isEncrypted ? .perParticipantKeys : .unencrypted,
      posthogUserId: nil, posthogApiHost: nil, posthogApiKey: nil, rageshakeSubmitUrl: nil,
      sentryDsn: nil, sentryEnvironment: nil)
    let config = VirtualElementCallWidgetConfig(
      intent: Self.widgetIntent(intent, isDirect: isDirect, isVoice: presentation.isVoice),
      skipLobby: presentation.skipLobby, header: .appBar,
      hideHeader: nil, preload: nil, appPrompt: false, confineToRoom: true,
      hideScreensharing: true, controlledAudioDevices: true,
      sendNotificationType: intent == .start ? .ring : nil)
    do {
      let settings = try newVirtualElementCallWidget(props: props, config: config)
      let urlText = try await generateWebviewUrl(
        widgetSettings: settings, room: room,
        props: ClientProperties(
          clientId: clientId, languageTag: Locale.preferredLanguages.first,
          theme: presentation.colorScheme == .light ? "light" : "dark"))
      guard let url = URL(string: urlText) else { throw RoomCallError.failed }
      let driver = try makeWidgetDriver(settings: settings)
      let capabilities = getElementCallRequiredPermissions(
        ownUserId: userId, ownDeviceId: deviceId)
      return ElementCallSession(
        url: url, userId: userId, client: client, room: room, driver: driver.driver,
        widgetId: widgetId, pipe: WidgetPipe(widgetId: widgetId, handle: driver.handle),
        capabilities: capabilities)
    } catch {
      throw .failed
    }
  }

  static func widgetIntent(_ intent: CallIntent, isDirect: Bool, isVoice: Bool = false) -> Intent {
    switch (intent, isDirect) {
    case (.start, false): .startCall
    case (.join, false): .joinExisting
    case (.start, true): isVoice ? .startCallDmVoice : .startCallDm
    case (.join, true): isVoice ? .joinExistingDmVoice : .joinExistingDm
    }
  }

  private func callURL(_ client: ClientProxy) async -> URL? {
    guard let userId = try? client.userId,
      case .value(let services) = await services(forUserId: userId), services.livekitService != nil
    else { return nil }
    return services.widgetURL ?? fallbackURL
  }

  private func services(forUserId userId: String) async
    -> ElementCallDiscovery.Load<
      ElementCallDiscovery.Services
    >
  {
    if let found, found.userId == userId { return .value(found.services) }
    let loaded = await discovery.load(forUserId: userId)
    if case .value(let services) = loaded { found = (userId, services) }
    return loaded
  }
}

extension Clock where Duration == Swift.Duration {
  func whenReady<Value: Sendable>(
    within readiness: Duration, every interval: Duration = .milliseconds(250),
    _ value: @Sendable () async -> Value?
  ) async -> Value? {
    let deadline = now.advanced(by: readiness)
    while true {
      if let found = await value() { return found }
      guard now < deadline, !Task.isCancelled else { return nil }
      try? await sleep(for: interval)
    }
  }
}

final class ElementCallSession: CallWidgetSession {
  let url: URL
  let userId: String
  let widgetId: String?
  private let pipe: WidgetPipe
  let running: Task<Void, Never>
  private let client: ClientProxy
  private let room: Room
  private let rings: AsyncStream<String>
  private let ringSent: AsyncStream<String>.Continuation

  init(
    url: URL, userId: String, client: ClientProxy, room: Room, driver: WidgetDriver,
    widgetId: String, pipe: WidgetPipe, capabilities: WidgetCapabilities
  ) {
    self.widgetId = widgetId
    (rings, ringSent) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
    self.client = client
    self.room = room
    self.url = url
    self.userId = userId
    self.pipe = pipe
    let provider = FixedCapabilities(capabilities: capabilities)
    running = Task { await driver.run(room: room, capabilitiesProvider: provider) }
  }

  var isAwaitingMessage: Bool { pipe.isReceiving }

  func messagesToWidget() async -> AsyncStream<String> {
    let pipe = pipe
    let ringSent = ringSent
    return AsyncStream { continuation in
      let reading = Task {
        while !Task.isCancelled, let message = await pipe.receive() {
          if let ringEventId = OutgoingRing.eventId(inDriverMessage: message) {
            ringSent.yield(ringEventId)
          }
          continuation.yield(message)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in reading.cancel() }
    }
  }

  func receiveFromWidget(_ message: String) async {
    pipe.send(message)
  }

  func peerDecline() async -> AsyncStream<Void> {
    RingObservation.peerDecline(
      of: rings, roomId: room.id(), keeping: client, ownUserId: userId)
  }

  func end() async {
    running.cancel()
    pipe.close()
    ringSent.finish()
  }
}

private enum RingInput: Sendable {
  case membersChanged
  case ringEvent(RingEventUpdate)
}

private final class FixedCapabilities: WidgetCapabilitiesProvider {
  private let capabilities: WidgetCapabilities

  init(capabilities: WidgetCapabilities) {
    self.capabilities = capabilities
  }

  func acquireCapabilities(capabilities: WidgetCapabilities) -> WidgetCapabilities {
    self.capabilities
  }
}

private final class RingStopListener: RoomMessageLikeEventsListener, @unchecked Sendable {
  private let type: String
  private let ringEventId: String
  private let onStop: @Sendable () -> Void

  init(type: String, ringEventId: String, onStop: @escaping @Sendable () -> Void) {
    self.type = type
    self.ringEventId = ringEventId
    self.onStop = onStop
  }

  func onEvent(event: RoomMessageLikeEvent) {
    guard
      IncomingRingStop.isStopRing(
        type: type, contentJSON: event.contentJson, ringEventId: ringEventId)
    else { return }
    onStop()
  }
}

private final class CallInfoListener: RoomInfoListener {
  private let onChange: @Sendable (RoomCallState) -> Void

  init(onChange: @escaping @Sendable (RoomCallState) -> Void) {
    self.onChange = onChange
  }

  func call(roomInfo: RoomInfo) {
    onChange(
      RoomCallState(
        isActive: roomInfo.hasRoomCall, participants: roomInfo.activeRoomCallParticipants))
  }
}
