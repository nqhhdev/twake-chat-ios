import Domain
import Foundation
import MatrixRustSDK

struct RoomMeetingsProxy: RoomMeetingsRepository {
  let clientProxy: @Sendable () async -> ClientProxy?

  func meetingStates(roomId: String) async -> [RoomMeetingState]? {
    guard let (client, room) = await room(roomId) else { return nil }
    guard !room.isSpace() else { return [] }
    guard
      let request = ClientServerRequest.make(
        client: client.client, path: "rooms/\(ClientServerRequest.encode(roomId))/state"),
      let state = await RoomStateStore.shared.read(
        accountId: Self.account(client), roomId: roomId, request: request)
    else { return nil }
    let states = RoomMeetingState.read(events: state.events)
    await client.meetingCards.keep(states, roomId: roomId)
    return states
  }

  func knownMeetingStates(roomId: String) async -> [RoomMeetingState] {
    guard let client = await clientProxy() else { return [] }
    if let state = await RoomStateStore.shared.cached(
      accountId: Self.account(client), roomId: roomId)
    {
      return RoomMeetingState.read(events: state.events)
    }
    return await client.meetingCards.states(roomId: roomId)
  }

  func knownMeetingCard(eventId: String, roomId: String) async -> MeetingCard? {
    await clientProxy()?.meetingCards.card(eventId: eventId, roomId: roomId)
  }

  func canManageMeetings(roomId: String) async -> Bool {
    guard let (_, room) = await room(roomId), !room.isSpace(), room.membership() == .joined,
      let powerLevels = try? await room.getPowerLevels()
    else { return false }
    return powerLevels.canOwnUserSendState(
      stateEvent: stateEventTypeFromString(s: MeetingCard.contentKey))
  }

  func meetingCard(eventId: String, roomId: String) async -> AsyncStream<MeetingCard?> {
    let (cards, continuation) = AsyncStream<MeetingCard?>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard let (client, room) = await room(roomId),
      let timeline = try? await Self.timeline(on: eventId, in: room)
    else {
      continuation.yield(nil)
      continuation.finish()
      return cards
    }
    let (diffs, diffsContinuation) = AsyncStream<[TimelineDiff]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let handle = await timeline.addListener(listener: DiffListener(diffsContinuation))
    let objects = SyncBoundObjects(entries: handle, objects: [room, timeline])
    guard await client.keepWhileSyncing(objects) else {
      await objects.cancelEntries()
      continuation.yield(nil)
      continuation.finish()
      return cards
    }
    let cache = client.meetingCards
    let reading = Task {
      let publish = { @Sendable in
        let card = await Self.card(eventId, in: timeline)
        if let card { await cache.keep(card, eventId: eventId, roomId: roomId) }
        continuation.yield(card)
      }
      await publish()
      for await _ in diffs {
        guard !Task.isCancelled else { break }
        await publish()
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in
      reading.cancel()
      diffsContinuation.finish()
      Task { await client.release(objects.id) }
    }
    timeline.retryDecryption(sessionIds: [])
    return cards
  }

  func currentMeetingCard(eventId: String, roomId: String) async -> MeetingCard? {
    guard let (client, room) = await room(roomId) else { return nil }
    return await client.meetingCards.resolve(eventId: eventId, roomId: roomId) {
      guard let timeline = try? await Self.timeline(on: eventId, in: room) else { return nil }
      return await Self.card(eventId, in: timeline)
    }
  }

  func rereadMeetingCard(eventId: String, roomId: String) async -> MeetingRead {
    guard let (client, room) = await room(roomId) else { return .failed }
    return await client.meetingCards.reread(eventId: eventId, roomId: roomId) {
      guard let timeline = try? await Self.timeline(on: eventId, in: room),
        let item = try? await timeline.getEventTimelineItemByEventId(eventId: eventId),
        case .msgLike(let content) = item.content
      else { return .failed }
      if case .unableToDecrypt = content.kind { return .failed }
      let card = await Self.card(eventId, in: timeline)
      return card.map(MeetingRead.card) ?? .unavailable
    }
  }

  func associateMeeting(eventId: String, roomId: String) async throws(RoomMeetingsError) {
    guard await canManageMeetings(roomId: roomId) else { throw .notAllowed }
    guard let (client, room) = await room(roomId),
      let timeline = try? await Self.timeline(on: eventId, in: room),
      let item = try? await timeline.getEventTimelineItemByEventId(eventId: eventId),
      case .msgLike = item.content
    else { throw .unavailable }
    let debug = item.lazyProvider.debugInfo()
    guard
      let card = MeetingCard.read(
        originalJSON: debug.originalJson, latestEditJSON: debug.latestEditJson)
    else { throw .unavailable }
    await RoomStateStore.shared.invalidate(accountId: Self.account(client), roomId: roomId)
    try await requireNotAssociated(card, eventId: eventId, roomId: roomId)
    let isEncrypted = (try? await room.latestEncryptionState()) != .notEncrypted
    guard
      let content = RoomMeetingContent.state(
        eventId: eventId, isEncrypted: isEncrypted, originalJSON: debug.originalJson,
        latestEditJSON: debug.latestEditJson)
    else { throw .unavailable }
    let stateKey = UUID().uuidString.lowercased()
    try await write(content, stateKey: stateKey, roomId: roomId)
    await client.meetingCards.keep(card, eventId: eventId, roomId: roomId)
    await client.meetingCards.add(
      RoomMeetingState(stateKey: stateKey, content: .pointer(eventId: eventId)), roomId: roomId)
  }

  func removeMeeting(stateKey: String, roomId: String) async throws(RoomMeetingsError) {
    guard await canManageMeetings(roomId: roomId) else { throw .notAllowed }
    try await write(Data("{}".utf8), stateKey: stateKey, roomId: roomId)
    await clientProxy()?.meetingCards.remove(stateKey: stateKey, roomId: roomId)
  }

  private func write(_ content: Data, stateKey: String, roomId: String)
    async throws(RoomMeetingsError)
  {
    let path =
      RoomDetailsProxy.statePath(MeetingCard.contentKey, roomId: roomId)
      + ClientServerRequest.encode(stateKey)
    guard let client = await clientProxy(),
      var request = ClientServerRequest.make(client: client.client, path: path, method: "PUT")
    else { throw .unavailable }
    request.httpBody = content
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    guard await ClientServerRequest.succeeds(request) else { throw .unavailable }
    await RoomStateStore.shared.invalidate(accountId: Self.account(client), roomId: roomId)
  }

  private static func account(_ client: ClientProxy) -> String {
    (try? client.userId) ?? ""
  }

  private func room(_ roomId: String) async -> (ClientProxy, Room)? {
    guard let client = await clientProxy(), let room = try? client.client.getRoom(roomId: roomId)
    else { return nil }
    return (client, room)
  }

  private static func timeline(on eventId: String, in room: Room) async throws -> Timeline {
    try await withTimeout(.seconds(15)) {
      try await TimelineProxy.timeline(
        in: room,
        configuration: TimelineConfiguration(
          focus: .event(
            eventId: eventId, numContextEvents: 0,
            threadMode: .automatic(hideThreadedEvents: false)),
          filter: .all, internalIdPrefix: "meeting-\(eventId)", dateDividerMode: .daily,
          trackReadReceipts: .disabled, reportUtds: false))
    }
  }

  private static func card(_ eventId: String, in timeline: Timeline) async -> MeetingCard? {
    guard let item = try? await timeline.getEventTimelineItemByEventId(eventId: eventId),
      case .msgLike = item.content
    else { return nil }
    let debug = item.lazyProvider.debugInfo()
    return MeetingCard.read(
      originalJSON: debug.originalJson, latestEditJSON: debug.latestEditJson)
  }
}
