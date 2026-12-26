import Domain
import Foundation
import MatrixRustSDK

struct RoomMeetingsProxy: RoomMeetingsRepository {
  let clientProxy: @Sendable () async -> ClientProxy?

  func meetingStates(roomId: String) async -> [RoomMeetingState]? {
    guard let (client, room) = await room(roomId), !room.isSpace(),
      let request = ClientServerRequest.make(
        client: client.client, path: "rooms/\(ClientServerRequest.encode(roomId))/state"),
      let (status, data) = await ClientServerRequest.answer(request), status == 200
    else { return nil }
    return RoomMeetingState.read(roomState: data)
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
    let reading = Task {
      continuation.yield(await Self.card(eventId, in: timeline))
      for await _ in diffs {
        guard !Task.isCancelled else { break }
        continuation.yield(await Self.card(eventId, in: timeline))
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
    guard let (_, room) = await room(roomId),
      let timeline = try? await Self.timeline(on: eventId, in: room)
    else { return nil }
    return await Self.card(eventId, in: timeline)
  }

  func associateMeeting(eventId: String, roomId: String) async throws(RoomMeetingsError) {
    guard await canManageMeetings(roomId: roomId) else { throw .notAllowed }
    guard let (_, room) = await room(roomId),
      let timeline = try? await Self.timeline(on: eventId, in: room),
      let item = try? await timeline.getEventTimelineItemByEventId(eventId: eventId),
      case .msgLike = item.content
    else { throw .unavailable }
    let debug = item.lazyProvider.debugInfo()
    guard
      let card = MeetingCard.read(
        originalJSON: debug.originalJson, latestEditJSON: debug.latestEditJson)
    else { throw .unavailable }
    let links = await meetingLinks(roomId: roomId)
    guard links.allowsAssociating(card, eventId: eventId) else { throw .duplicate }
    let isEncrypted = (try? await room.latestEncryptionState()) != .notEncrypted
    guard
      let content = RoomMeetingContent.state(
        eventId: eventId, isEncrypted: isEncrypted, originalJSON: debug.originalJson,
        latestEditJSON: debug.latestEditJson)
    else { throw .unavailable }
    try await write(content, stateKey: UUID().uuidString.lowercased(), roomId: roomId)
  }

  func removeMeeting(stateKey: String, roomId: String) async throws(RoomMeetingsError) {
    guard await canManageMeetings(roomId: roomId) else { throw .notAllowed }
    try await write(Data("{}".utf8), stateKey: stateKey, roomId: roomId)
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
