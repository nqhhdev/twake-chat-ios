import AppShared
import Domain
import Foundation
import MatrixRustSDK

public actor AccountCallDecliner: CallDeclining {
  public struct SessionLocation: Sendable {
    public let storeDirectory: URL
    public let sessionStore: KeychainSessionStore

    public init(storeDirectory: URL, sessionStore: KeychainSessionStore) {
      self.storeDirectory = storeDirectory
      self.sessionStore = sessionStore
    }
  }

  static let lockHolderName = "decline"
  private static let declineType = "org.matrix.msc4310.rtc.decline"
  static let requestTimeout: TimeInterval = 10

  private let locate: @Sendable (String) -> SessionLocation?
  private let requestTimeout: TimeInterval
  private let roomTimeout: Duration
  private let released: @Sendable (ClientProxy) -> Void

  public init(locate: @escaping @Sendable (String) -> SessionLocation?) {
    self.init(locate: locate, released: { _ in })
  }

  init(
    locate: @escaping @Sendable (String) -> SessionLocation?,
    released: @escaping @Sendable (ClientProxy) -> Void,
    requestTimeout: TimeInterval = AccountCallDecliner.requestTimeout,
    roomTimeout: Duration = .seconds(10)
  ) {
    self.locate = locate
    self.requestTimeout = requestTimeout
    self.roomTimeout = roomTimeout
    self.released = released
  }

  public func decline(roomId: String, eventId: String, accountSlot: String) async {
    await withClient(of: accountSlot, "Decline") { client in
      do {
        try await send(roomId: roomId, ringEventId: eventId, with: client)
      } catch {
        DebugLog.failure("declineOtherAccount", error)
      }
    }
  }

  public func isJoined(roomId: String, accountSlot: String) async -> Bool? {
    await withClient(of: accountSlot, "Call") { client in
      (try? client.client.getRoom(roomId: roomId))?.membership() == .joined
    }
  }

  private func withClient<Value: Sendable>(
    of accountSlot: String, _ purpose: String, _ body: (ClientProxy) async -> Value
  ) async -> Value? {
    guard let location = locate(accountSlot), let stored = try? location.sessionStore.load(),
      FileManager.default.fileExists(atPath: location.storeDirectory.path(percentEncoded: false))
    else { return nil }
    await RetiringClients.end(at: location.storeDirectory)
    do {
      let client = try await StoreLock.retrying {
        try await ClientProxy.restore(
          session: UserSessionMapper.sdkSession(from: stored),
          storeDirectory: location.storeDirectory, sessionStore: location.sessionStore,
          lockHolderName: Self.lockHolderName)
      }
      let value = await body(client)
      await client.pauseSync()
      released(client)
      return value
    } catch {
      DebugLog.failure("restoreFor\(purpose)", error)
      return nil
    }
  }

  private func send(roomId: String, ringEventId: String, with client: ClientProxy) async throws {
    guard let room = try await client.room(id: roomId, timeout: roomTimeout) else { return }
    let relation = ["rel_type": "m.reference", "event_id": ringEventId]
    let body = try JSONSerialization.data(withJSONObject: ["m.relates_to": relation])
    let content = String(decoding: body, as: UTF8.self)
    let timeout = UInt64(requestTimeout * 1000)
    _ = try await StoreLock.retrying {
      try await room.sendRaw(
        eventType: Self.declineType, content: content,
        requestConfigOverride: RequestConfigOverride(
          retryLimit: 2, timeout: timeout))
    }
  }

  public func endedElsewhere(roomId: String, eventId: String, accountSlot: String) async -> Bool {
    guard let location = locate(accountSlot), let stored = try? location.sessionStore.load() else {
      return false
    }
    let room = "rooms/\(ClientServerRequest.encode(roomId))"
    let ring = ClientServerRequest.encode(eventId)
    let timeout = requestTimeout
    async let event = Self.json("\(room)/event/\(ring)", as: stored, timeout: timeout)
    async let state = Self.json("\(room)/state", as: stored, timeout: timeout)
    async let relations = Self.json(
      "\(room)/relations/\(ring)/m.reference", version: "v1", as: stored, timeout: timeout)
    var rule = OwnDeviceRingRule(userId: stored.userId, deviceId: stored.deviceId)
    rule.ringSentAt = Self.sentAt(await event)
    rule.members = (await state as? [[String: Any]] ?? []).compactMap(Self.callMember)
    let related = (await relations as? [String: Any])?["chunk"] as? [[String: Any]] ?? []
    rule.declinedBy = related.compactMap { $0["sender"] as? String }
    return rule.signal(now: Date()) != nil
  }

  private static func json(
    _ path: String, version: String = "v3", as stored: StoredSession, timeout: TimeInterval
  ) async -> Any? {
    guard
      var request = ClientServerRequest.make(
        homeserver: stored.homeserverURL, accessToken: stored.accessToken, path: path,
        version: version)
    else { return nil }
    request.timeoutInterval = timeout
    guard let (status, data) = await ClientServerRequest.answer(request), status == 200 else {
      return nil
    }
    return try? JSONSerialization.jsonObject(with: data)
  }

  private static func sentAt(_ event: Any?) -> Date? {
    ((event as? [String: Any])?["origin_server_ts"] as? NSNumber)
      .map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
  }

  private static func callMember(_ event: [String: Any]) -> CallMemberEvent? {
    guard event["type"] as? String == "org.matrix.msc3401.call.member",
      let sender = event["sender"] as? String, let sentAt = sentAt(event),
      let content = event["content"],
      let body = try? JSONSerialization.data(withJSONObject: content)
    else { return nil }
    return CallMemberEvent(
      sender: sender, contentJSON: String(decoding: body, as: UTF8.self), sentAt: sentAt)
  }
}
