import Domain
import Foundation
import MatrixRustSDK

struct RoomLeaving: Sendable {
  private static let chunkSize: UInt32 = 500

  private let clientProxy: @Sendable () async -> ClientProxy?
  private let sends: SendRegister
  private let holds: HeldSendQueues

  init(authentication: MatrixAuthenticationRepository) {
    clientProxy = { await authentication.clientProxy }
    sends = authentication.sends
    holds = authentication.heldSendQueues
  }

  func standing(roomId: String) async -> LeaveStanding? {
    guard let room = await room(roomId), let info = try? await room.roomInfo(),
      let powerLevels = try? await room.getPowerLevels(),
      let iterator = try? await room.members()
    else { return nil }
    var seats: [LeaveSeat] = []
    let ownUserId = room.ownUserId()
    while let chunk = iterator.nextChunk(chunkSize: Self.chunkSize) {
      seats += chunk.map {
        LeaveSeat(
          isOwn: $0.userId == ownUserId, isJoined: Self.isJoined($0.membership),
          powerLevel: RoomDetailsProxy.level($0.powerLevel))
      }
    }
    return LeaveStanding.of(
      seats: seats, joinedCount: Int(clamping: info.joinedMembersCount),
      canChangeRoles: powerLevels.canOwnUserSendState(stateEvent: .roomPowerLevels),
      isDirect: info.isDirect, needsInvitation: Self.needsInvitation(info.joinRule))
  }

  private static func isJoined(_ membership: MembershipState) -> Bool {
    if case .join = membership { true } else { false }
  }

  static func needsInvitation(_ rule: JoinRule?) -> Bool {
    switch rule {
    case .invite, .knock, .private: true
    default: false
    }
  }

  func unsent(in roomIds: [String]) async -> [String: LeaveUnsent]? {
    guard let client = await clientProxy()?.client,
      let queued = await SendQueues.queued(client)
    else { return nil }
    var found: [String: LeaveUnsent] = [:]
    for roomId in roomIds {
      let waiting = queued[roomId]?.count ?? 0
      var messages = 0
      if waiting > 0, let room = try? client.getRoom(roomId: roomId),
        let timeline = try? await room.timeline()
      {
        let pending = await Self.pending(in: timeline, ownUserId: room.ownUserId())
        messages = min(waiting, pending.count { $0.target == .event })
      }
      found[roomId] = LeaveUnsent(
        messages: messages + sends.active(in: roomId), changes: waiting - messages,
        hasVoiceNote: sends.hasVoiceNote(in: roomId))
    }
    return found
  }

  func scheduledCounts(in roomIds: [String]) async -> [String: Int]? {
    guard let client = await clientProxy()?.client else { return nil }
    let open = roomIds.filter {
      (try? client.getRoom(roomId: $0))?.encryptionState() != .encrypted
    }
    guard !open.isEmpty else { return [:] }
    guard let answer = await Self.scheduled(client: client) else { return nil }
    return open.reduce(into: [:]) { counts, roomId in
      counts[roomId] = DelayedEvents.scheduled(answer, roomId: roomId).count
    }
  }

  func leave(_ room: Room) async throws {
    let roomId = room.id()
    let wasHeld = holds.contains(roomId)
    let client = await clientProxy()?.client
    var waiting = false
    if let client, let queued = await SendQueues.queued(client) {
      waiting = queued[roomId] != nil
    }
    var wasSending = false
    if waiting, await SendQueues.prepare(room) {
      holds.add(roomId)
      wasSending = room.isSendQueueEnabled()
      room.enableSendQueue(enable: false)
    }
    do { try await room.leave() } catch {
      if !wasHeld { holds.remove(roomId) }
      if wasSending { room.enableSendQueue(enable: true) }
      throw error
    }
    guard let client else { return }
    if waiting { await discardQueued(in: room, client: client) }
    await cancelScheduled(roomId: roomId, client: client)
  }

  private func discardQueued(in room: Room, client: Client) async {
    do {
      let timeline = try await room.timeline()
      for entry in await Self.pending(in: timeline, ownUserId: room.ownUserId()) {
        do {
          _ = try await timeline.abortSend(itemId: entry.itemId, target: entry.target)
        } catch {
          DebugLog.failure("abortSendOnLeave", error)
        }
      }
    } catch {
      DebugLog.failure("discardQueuedOnLeave", error)
    }
    let roomId = room.id()
    guard let queued = await SendQueues.queued(client), queued[roomId] == nil else { return }
    holds.remove(roomId)
    if await SendQueues.prepare(room) { room.enableSendQueue(enable: true) }
  }

  private func cancelScheduled(roomId: String, client: Client) async {
    guard let answer = await Self.scheduled(client: client) else { return }
    for message in DelayedEvents.scheduled(answer, roomId: roomId) {
      _ = await DelayedEvents.update(id: message.id, action: "cancel", client: client)
    }
  }

  private static func pending(in timeline: Timeline, ownUserId: String) async -> [PendingSend] {
    let (batches, continuation) = AsyncStream<[TimelineDiff]>.makeStream()
    let handle = await timeline.addListener(listener: DiffListener(continuation))
    defer { handle.cancel() }
    let first = try? await withTimeout(.seconds(3)) {
      var iterator = batches.makeAsyncIterator()
      return await iterator.next()
    }
    var items: [MatrixRustSDK.TimelineItem] = []
    for diff in first ?? [] { ListDiff(diff).apply(to: &items) }
    return items.compactMap { $0.asEvent() }.flatMap { pending(on: $0, ownUserId: ownUserId) }
  }

  private static func pending(on event: EventTimelineItem, ownUserId: String) -> [PendingSend] {
    let itemId = event.eventOrTransactionId
    if case .transactionId = itemId { return [PendingSend(itemId: itemId, target: .event)] }
    var found: [PendingSend] = []
    if isPending(event.editSendState) { found.append(.init(itemId: itemId, target: .edit)) }
    if isPending(event.redactionSendState) {
      found.append(.init(itemId: itemId, target: .redaction))
    }
    for reaction in event.reactions
    where reaction.senders.contains(where: {
      $0.senderId == ownUserId && isPending($0.sendState)
    }) {
      found.append(.init(itemId: itemId, target: .reaction(key: reaction.key)))
    }
    return found
  }

  private static func isPending(_ state: EventSendState?) -> Bool {
    switch state {
    case .notSentYet, .sendingFailed: true
    default: false
    }
  }

  private static func scheduled(client: Client) async -> [String: Any]? {
    guard
      let request = ClientServerRequest.make(
        client: client, path: "delayed_events?status=scheduled", version: DelayedEvents.version),
      let (status, body) = await ClientServerRequest.answer(request)
    else { return nil }
    if [400, 404, 405].contains(status) { return [:] }
    guard status == 200 else { return nil }
    return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
  }

  private func room(_ roomId: String) async -> Room? {
    try? await clientProxy()?.client.getRoom(roomId: roomId)
  }
}

private struct PendingSend {
  let itemId: EventOrTransactionId
  let target: SendTarget
}
