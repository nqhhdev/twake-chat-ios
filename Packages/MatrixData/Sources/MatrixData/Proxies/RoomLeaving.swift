import Domain
import Foundation
import MatrixRustSDK
import os

struct RoomLeaving: Sendable {
  private static let chunkSize: UInt32 = 500

  private let clientProxy: @Sendable () async -> ClientProxy?
  private let sends: SendRegister

  init(authentication: MatrixAuthenticationRepository) {
    clientProxy = { await authentication.clientProxy }
    sends = authentication.sends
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

  func unsent(roomId: String) async -> LeaveUnsent? {
    guard let client = await clientProxy()?.client,
      let queued = await Self.queued(in: roomId, client: client)
    else { return nil }
    return LeaveUnsent(
      messages: queued.count + sends.active(in: roomId),
      hasVoiceNote: sends.hasVoiceNote(in: roomId))
  }

  func scheduledCount(roomId: String) async -> Int? {
    guard let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId)
    else { return nil }
    if room.encryptionState() == .encrypted { return 0 }
    return await Self.scheduledIds(in: roomId, client: client)?.count
  }

  func leave(_ room: Room) async throws {
    let wasSending = room.isSendQueueEnabled()
    room.enableSendQueue(enable: false)
    do { try await room.leave() } catch {
      if wasSending { room.enableSendQueue(enable: true) }
      throw error
    }
    await discardUnsent(of: room)
  }

  private func discardUnsent(of room: Room) async {
    guard let client = await clientProxy()?.client else { return }
    let roomId = room.id()
    if let queued = await Self.queued(in: roomId, client: client), !queued.isEmpty {
      do {
        let timeline = try await room.timeline()
        for transactionId in queued {
          try await timeline.redactEvent(
            eventOrTransactionId: .transactionId(transactionId: transactionId), reason: nil)
        }
      } catch {
        DebugLog.failure("discardUnsentOnLeave", error)
      }
    }
    for id in await Self.scheduledIds(in: roomId, client: client) ?? [] {
      _ = await DelayedEvents.update(id: id, action: "cancel", client: client)
    }
  }

  private func room(_ roomId: String) async -> Room? {
    try? await clientProxy()?.client.getRoom(roomId: roomId)
  }

  private static func queued(in roomId: String, client: Client) async -> [String]? {
    let listener = QueuedMessages(roomId: roomId)
    do {
      try await client.subscribeToSendQueueUpdates(listener: listener).cancel()
    } catch {
      DebugLog.failure("queuedMessages", error)
      return nil
    }
    return listener.transactionIds
  }

  private static func scheduledIds(in roomId: String, client: Client) async -> [String]? {
    guard
      let request = ClientServerRequest.make(
        client: client, path: "delayed_events?status=scheduled", version: DelayedEvents.version),
      let (status, body) = await ClientServerRequest.answer(request)
    else { return nil }
    if [400, 404, 405].contains(status) { return [] }
    guard status == 200,
      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return nil }
    return DelayedEvents.scheduled(object, roomId: roomId).map(\.id)
  }
}

private final class QueuedMessages: SendQueueRoomUpdateListener {
  private let roomId: String
  private let found = OSAllocatedUnfairLock<[String]>(initialState: [])

  init(roomId: String) {
    self.roomId = roomId
  }

  var transactionIds: [String] { found.withLock { $0 } }

  func onUpdate(roomId: String, update: RoomSendQueueUpdate) {
    guard roomId == self.roomId, case .newLocalEvent(let transactionId) = update else { return }
    found.withLock { $0.append(transactionId) }
  }
}
