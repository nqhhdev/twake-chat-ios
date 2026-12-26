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

  func followMeeting(eventId: String, roomId: String) async -> AsyncStream<MeetingRead> {
    let (reads, continuation) = AsyncStream<MeetingRead>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    guard let (client, room) = await room(roomId) else {
      continuation.yield(.failed)
      continuation.finish()
      return reads
    }
    guard let timeline = try? await Self.timeline(on: eventId, in: room) else {
      continuation.yield(await Self.openFailure(eventId, in: room))
      continuation.finish()
      return reads
    }
    let (diffs, diffsContinuation) = AsyncStream<[TimelineDiff]>.makeStream(
      bufferingPolicy: .bufferingNewest(1))
    let handle = await timeline.addListener(listener: DiffListener(diffsContinuation))
    let objects = SyncBoundObjects(entries: handle, objects: [room, timeline])
    guard await client.keepWhileSyncing(objects) else {
      await objects.cancelEntries()
      continuation.yield(.failed)
      continuation.finish()
      return reads
    }
    let cache = client.meetingCards
    let reading = Task {
      let publish = { @Sendable in
        let read = await Self.read(eventId, in: timeline)
        if let card = read.card { await cache.keep(card, eventId: eventId, roomId: roomId) }
        continuation.yield(read)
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
    return reads
  }

  func readMeeting(eventId: String, roomId: String) async -> MeetingRead {
    guard let (client, room) = await room(roomId) else { return .failed }
    return await client.meetingCards.resolve(eventId: eventId, roomId: roomId) {
      await Self.read(eventId, in: room)
    }
  }

  func rereadMeetingCard(eventId: String, roomId: String) async -> MeetingRead {
    guard let (client, room) = await room(roomId) else { return .failed }
    return await client.meetingCards.reread(eventId: eventId, roomId: roomId) {
      await Self.read(eventId, in: room)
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

  private static func read(_ eventId: String, in room: Room) async -> MeetingRead {
    guard let timeline = try? await timeline(on: eventId, in: room) else {
      return await openFailure(eventId, in: room)
    }
    return await read(eventId, in: timeline)
  }

  private static func openFailure(_ eventId: String, in room: Room) async -> MeetingRead {
    do {
      _ = try await room.loadOrFetchEvent(eventId: eventId)
      return .failed
    } catch ClientError.MatrixApi(let kind, _, _, _) where kind == .notFound {
      return .unavailable
    } catch {
      return .failed
    }
  }

  private static func read(_ eventId: String, in timeline: Timeline) async -> MeetingRead {
    guard let item = try? await timeline.getEventTimelineItemByEventId(eventId: eventId),
      case .msgLike(let content) = item.content
    else { return .unavailable }
    if case .unableToDecrypt = content.kind { return .undecrypted }
    let debug = item.lazyProvider.debugInfo()
    let card = MeetingCard.read(
      originalJSON: debug.originalJson, latestEditJSON: debug.latestEditJson)
    return card.map(MeetingRead.card) ?? .unavailable
  }
}

public struct MeetingReminderProxy: MeetingReminderRepository {
  private let clientProxy: @Sendable () async -> ClientProxy?

  public init(authentication: MatrixAuthenticationRepository) {
    clientProxy = { await authentication.clientProxy }
  }

  public func meetingUpdates() async -> AsyncStream<String> {
    await clientProxy()?.meetingCards.updates() ?? AsyncStream { $0.finish() }
  }

  public func knownRoomMeetings(roomId: String) async -> [RoomMeeting]? {
    guard let cards = await clientProxy()?.meetingCards,
      let states = await cards.knownStates(roomId: roomId)
    else { return nil }
    var meetings: [RoomMeeting] = []
    for state in states {
      switch state.content {
      case .meeting(let card):
        meetings.append(RoomMeeting(stateKey: state.stateKey, card: card))
      case .pointer(let eventId):
        if await cards.isGone(eventId: eventId, roomId: roomId) { continue }
        meetings.append(
          RoomMeeting(
            stateKey: state.stateKey, eventId: eventId,
            card: await cards.card(eventId: eventId, roomId: roomId)))
      }
    }
    return meetings
  }

  public func reminderRoomState(roomId: String) async -> MeetingReminderRoomState {
    guard let client = await clientProxy(), let room = try? client.client.getRoom(roomId: roomId)
    else { return MeetingReminderRoomState() }
    let isLeft = room.membership() == .left || room.membership() == .banned
    let mode = (try? await room.roomInfo())?.cachedUserDefinedNotificationMode
    return MeetingReminderRoomState(isLeft: isLeft, isMuted: mode == .mute)
  }
}
