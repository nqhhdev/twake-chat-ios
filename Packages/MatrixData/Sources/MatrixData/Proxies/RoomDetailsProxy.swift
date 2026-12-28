import AppShared
import Domain
import Foundation
import MatrixRustSDK
import Synchronization

/// `RoomDetailsRepository` on the SDK room (ADR 0006): room info, members and leaving. Nothing here logs.
public actor RoomDetailsProxy: RoomDetailsRepository {
  /// How many members one read takes from the SDK's member iterator.
  static let chunkSize: UInt32 = 500

  nonisolated let clientProxy: @Sendable () async -> ClientProxy?
  private let mustEncrypt: MustEncryptRooms
  private let leaving: RoomLeaving
  private let presenceStore: PresenceStore
  let capabilities: (any ServerCapabilitiesRepository)?
  private let mutualRooms = MutualRoomsLookup()
  private let memoryWarnings = MemoryWarnings()
  private let index: MessageIndex?
  public nonisolated let reports: (any ReportRepository)?
  public nonisolated var roomMeetings: (any RoomMeetingsRepository)? {
    RoomMeetingsProxy(clientProxy: clientProxy)
  }

  public init(
    authentication: MatrixAuthenticationRepository,
    capabilities: (any ServerCapabilitiesRepository)? = nil,
    index: MessageIndex? = nil,
    reports: (any ReportRepository)? = nil,
    isActive: @escaping @Sendable () -> Bool = { true },
    isPresencePaused: @escaping @Sendable () async -> Bool = { false }
  ) {
    self.reports = reports
    let clientProxy: @Sendable () async -> ClientProxy? = { await authentication.clientProxy }
    self.clientProxy = clientProxy
    mustEncrypt = authentication.mustEncryptRooms
    leaving = RoomLeaving(authentication: authentication)
    self.capabilities = capabilities
    self.index = index
    presenceStore = PresenceStore(
      read: { userId in await Self.readPresence(userId, clientProxy: clientProxy) },
      isActive: isActive, isPaused: isPresencePaused)
    memoryWarnings.follow { [presenceStore, mutualRooms] in
      Task {
        await presenceStore.trimMemory()
        await mutualRooms.trimMemory()
      }
    }
  }

  private static func readPresence(
    _ userId: String, clientProxy: @Sendable () async -> ClientProxy?
  ) async -> PresenceReading {
    guard let client = await clientProxy(),
      let request = ClientServerRequest.make(
        client: client.client, path: "presence/\(ClientServerRequest.encode(userId))/status"),
      let answer = await ClientServerRequest.answer(request)
    else { return .unavailable }
    return PresenceReading.parse(status: answer.0, body: answer.1)
  }

  public func channelSettings(roomId: String) async -> ChannelSettings? {
    guard let client = await clientProxy(), let room = try? await room(roomId),
      let info = try? await room.roomInfo(), !info.isDirect
    else { return nil }
    let ownUserId = room.ownUserId()
    let powerLevels = try? await room.getPowerLevels()
    let canInvite = (try? powerLevels?.canUserInvite(userId: ownUserId)) ?? false
    let level = powerLevels?.userPowerLevels()[ownUserId] ?? 0
    let gifsContent = await stateContent(
      ChannelSettings.gifsStateType, roomId: roomId, client: client)
    let canChangePage = PublicPage.canChange(
      canInvite: canInvite, powerLevel: level,
      maySend: powerLevels?.canOwnUserSendState(
        stateEvent: stateEventTypeFromString(s: PublicPage.stateType)) ?? false)
    return ChannelSettings(
      isOwner: ChannelSettings.isOwner(canInvite: canInvite, powerLevel: level),
      gifsEnabled: ChannelSettings.isEnabled(gifsContent) != false,
      publicPage: await publicPage(
        of: room, info: info, canChange: canChangePage, client: client))
  }

  private func publicPage(of room: Room, info: RoomInfo, canChange: Bool, client: ClientProxy) async
    -> PublicPage?
  {
    guard !info.isDirect, !info.isSpace,
      let base = await capabilities?.current().publicPagesURL
    else { return nil }
    let isOffered = PublicPage.isOffered(
      isDirect: info.isDirect, isSpace: info.isSpace,
      isUnencrypted: await isUnencrypted(room),
      joinRule: Self.joinRule(info.joinRule),
      historyVisibility: Self.historyVisibility(info.historyVisibility))
    let link = PublicPage.link(
      base: base, alias: info.canonicalAlias, roomId: info.id,
      serverName: ServerCapabilitiesParser.serverName(ofUserId: room.ownUserId()))
    return PublicPage(
      isEnabled: await isPublicPageEnabled(roomId: info.id, client: client),
      canChange: canChange, link: isOffered == true ? link : nil,
      isKnownNotPublic: isOffered == false)
  }

  private func isUnencrypted(_ room: Room) async -> Bool? {
    switch try? await room.latestEncryptionState() {
    case .notEncrypted: true
    case .encrypted: false
    default: nil
    }
  }

  private func isPublicPageEnabled(roomId: String, client: ClientProxy) async -> Bool? {
    guard
      let request = ClientServerRequest.make(
        client: client.client, path: Self.statePath(PublicPage.stateType, roomId: roomId))
    else { return nil }
    let answer = await ClientServerRequest.answer(request)
    let content = answer.flatMap {
      try? JSONSerialization.jsonObject(with: $0.1) as? [String: Any]
    }
    return PublicPage.isEnabled(status: answer?.0, content: content)
  }

  public func setGifs(_ enabled: Bool, roomId: String) async throws(RoomDetailsError) {
    try await sendState(ChannelSettings.gifsStateType, enabled: enabled, roomId: roomId)
  }

  public func setPublicPage(_ enabled: Bool, roomId: String) async throws(RoomDetailsError) {
    try await sendState(PublicPage.stateType, enabled: enabled, roomId: roomId)
  }

  static func statePath(_ type: String, roomId: String) -> String {
    "rooms/\(ClientServerRequest.encode(roomId))/state/\(type)/"
  }

  private func stateContent(_ type: String, roomId: String, client: ClientProxy) async
    -> [String: Any]?
  {
    guard
      let request = ClientServerRequest.make(
        client: client.client, path: Self.statePath(type, roomId: roomId))
    else { return nil }
    return await ClientServerRequest.object(request)
  }

  private func sendState(_ type: String, enabled: Bool, roomId: String)
    async throws(RoomDetailsError)
  {
    guard let client = await clientProxy(),
      let request = ClientServerRequest.make(
        client: client.client, path: Self.statePath(type, roomId: roomId), method: "PUT",
        json: ["enabled": enabled])
    else { throw .requestFailed }
    guard await ClientServerRequest.succeeds(request) else { throw .requestFailed }
  }

  public func details(roomId: String) async throws(RoomDetailsError) -> RoomDetails {
    let room = try await room(roomId)
    do {
      let info = try await room.roomInfo()
      let isEncrypted = await room.isEncrypted()
      let ownUserId = room.ownUserId()
      let powerLevels = try? await room.getPowerLevels()
      let canEdit =
        (try? powerLevels?.canUserSendState(userId: ownUserId, stateEvent: .roomName)) ?? false
      let canInvite = (try? powerLevels?.canUserInvite(userId: ownUserId)) ?? false
      let canChangeAccess = powerLevels?.canOwnUserSendState(stateEvent: .roomJoinRules) ?? false
      let canEncrypt = powerLevels?.canOwnUserSendState(stateEvent: .roomEncryption) ?? false
      return RoomDetails(
        id: info.id, name: RoomSummaryMapper.name(info.displayName),
        topic: info.topic.flatMap { $0.isEmpty ? nil : $0 }, alias: info.canonicalAlias,
        isDirect: info.isDirect,
        isEncrypted: isEncrypted, isPublic: info.isPublic ?? false,
        joinedMemberCount: Int(clamping: info.joinedMembersCount), canEdit: canEdit,
        canInvite: canInvite, avatar: RoomSummaryMapper.avatar(of: info),
        joinRule: Self.joinRule(info.joinRule), canChangeAccess: canChangeAccess && !info.isDirect,
        canEnableEncryption: canEncrypt && !isEncrypted,
        canBan: powerLevels?.canOwnUserBan() ?? false,
        canRedactOthers: powerLevels?.canOwnUserRedactOther() ?? false,
        successorRoomId: info.successorRoom?.roomId,
        directUserId: info.isDirect && info.heroes.count == 1 ? info.heroes.first?.userId : nil,
        canSendMessages: powerLevels?.canOwnUserSendMessage(message: .roomMessage) ?? true,
        canNotifyRoom: !info.isDirect
          && (powerLevels?.canOwnUserTriggerRoomNotification() ?? false),
        isBroadcast: !info.isDirect && !info.isSpace
          && (powerLevels?.values().eventsDefault ?? 0) >= 50,
        canPin: powerLevels?.canOwnUserPinUnpin() ?? true,
        historyVisibility: Self.historyVisibility(info.historyVisibility),
        canChangeHistoryVisibility: !info.isDirect && !info.isSpace
          && (powerLevels?.canOwnUserSendState(stateEvent: .roomHistoryVisibility) ?? false),
        canManageMeetings: !info.isSpace
          && (powerLevels?.canOwnUserSendState(
            stateEvent: stateEventTypeFromString(s: MeetingCard.contentKey)) ?? false)
      )
    } catch {
      throw .requestFailed
    }
  }

  public func members(roomId: String) async throws(RoomDetailsError) -> [Domain.RoomMember] {
    try await readMembers(roomId: roomId, sync: true)
  }

  public func membersNoSync(roomId: String) async throws(RoomDetailsError) -> [Domain.RoomMember] {
    try await readMembers(roomId: roomId, sync: false)
  }

  private func readMembers(roomId: String, sync: Bool) async throws(RoomDetailsError)
    -> [Domain.RoomMember]
  {
    let room = try await room(roomId)
    do {
      let iterator = sync ? try await room.members() : try await room.membersNoSync()
      var all: [MatrixRustSDK.RoomMember] = []
      while let chunk = iterator.nextChunk(chunkSize: Self.chunkSize) { all += chunk }
      let ownUserId = room.ownUserId()
      let powerLevels = try? await room.getPowerLevels()
      let canKick = powerLevels?.canOwnUserKick() ?? false
      let canBan = powerLevels?.canOwnUserBan() ?? false
      let canChangeRoles = powerLevels?.canOwnUserSendState(stateEvent: .roomPowerLevels) ?? false
      let ownLevel = all.first { $0.userId == ownUserId }.map { Self.level($0.powerLevel) } ?? 0
      var members: [Domain.RoomMember] = []
      for member in all {
        let membership: Domain.RoomMember.Membership
        switch member.membership {
        case .join: membership = .joined
        case .invite: membership = .invited
        default: continue
        }
        let isOwn = member.userId == ownUserId
        let outranked = !isOwn && Self.level(member.powerLevel) < ownLevel
        members.append(
          .init(
            id: member.userId, displayName: member.displayName, membership: membership,
            avatar: RoomSummaryMapper.avatar(member.avatarUrl),
            role: Self.role(member.suggestedRoleForPowerLevel), isOwn: isOwn,
            canBeRemoved: canKick && outranked, canBeBanned: canBan && outranked,
            assignableRoles: canChangeRoles && outranked
              ? Self.assignableRoles(ownLevel: ownLevel) : []))
      }
      return members.sorted {
        $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
      }
    } catch {
      throw .requestFailed
    }
  }

  public func leave(roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    let info = try? await room.roomInfo()
    do {
      try await leaving.leave(room)
      mustEncrypt.remove(roomId)
    } catch {
      throw .requestFailed
    }
    await index?.removeRoom(roomId)
    if let client = await clientProxy()?.client {
      await ArchiveAccountData.archive(room, info: info, client: client)
    }
  }

  public func leaveStanding(roomId: String) async -> LeaveStanding? {
    await leaving.standing(roomId: roomId)
  }

  public func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]? {
    await leaving.unsent(in: roomIds)
  }

  public func scheduledCounts(in roomIds: [String]) async -> [String: Int]? {
    await leaving.scheduledCounts(in: roomIds)
  }

  public func notificationMode(roomId: String) async throws(RoomDetailsError)
    -> (mode: NotificationMode, isDefault: Bool)
  {
    let room = try await room(roomId)
    guard let client = await clientProxy() else { throw .notSignedIn }
    do {
      let isEncrypted = await room.isEncrypted()
      let isDirect = await room.isDirect()
      let settings = try await client.client.getNotificationSettings().getRoomNotificationSettings(
        roomId: roomId, isEncrypted: isEncrypted, isOneToOne: isDirect)
      return (NotificationModeMapper.domain(settings.mode), settings.isDefault)
    } catch {
      throw .requestFailed
    }
  }

  public func setNotificationMode(_ mode: NotificationMode?, roomId: String)
    async throws(RoomDetailsError)
  {
    guard let client = await clientProxy() else { throw .notSignedIn }
    let settings = await client.client.getNotificationSettings()
    do {
      if let mode {
        try await settings.setRoomNotificationMode(
          roomId: roomId, mode: NotificationModeMapper.sdk(mode))
      } else {
        try await settings.restoreDefaultRoomNotificationMode(roomId: roomId)
      }
    } catch {
      throw .requestFailed
    }
  }

  public func rename(_ name: String, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do { try await room.setName(name: name) } catch { throw .requestFailed }
  }

  public func setTopic(_ topic: String, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do { try await room.setTopic(topic: topic) } catch { throw .requestFailed }
  }

  public func setAvatar(_ picture: PictureUpload, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    let info = ImageInfo(
      height: UInt64(max(0, picture.height)), width: UInt64(max(0, picture.width)),
      mimetype: picture.mimeType, size: UInt64(picture.data.count), thumbnailInfo: nil,
      thumbnailSource: nil, blurhash: nil, isAnimated: nil)
    do {
      try await room.uploadAvatar(mimeType: picture.mimeType, data: picture.data, mediaInfo: info)
    } catch {
      throw .requestFailed
    }
  }

  public func removeAvatar(roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do { try await room.removeAvatar() } catch { throw .requestFailed }
  }

  public func remove(userId: String, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do {
      try await room.kickUser(userId: userId, reason: nil)
    } catch {
      throw .requestFailed
    }
  }

  public func ban(userId: String, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do { try await room.banUser(userId: userId, reason: nil) } catch { throw .requestFailed }
  }

  public func banned(roomId: String) async throws(RoomDetailsError) -> [Domain.RoomMember] {
    let room = try await room(roomId)
    do {
      let iterator = try await room.members()
      var banned: [Domain.RoomMember] = []
      while let chunk = iterator.nextChunk(chunkSize: Self.chunkSize) {
        for member in chunk where member.membership == .ban {
          banned.append(
            .init(
              id: member.userId, displayName: member.displayName, membership: .banned,
              avatar: RoomSummaryMapper.avatar(member.avatarUrl)))
        }
      }
      return banned.sorted {
        $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
      }
    } catch {
      throw .requestFailed
    }
  }

  public func unban(userId: String, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do { try await room.unbanUser(userId: userId, reason: nil) } catch { throw .requestFailed }
  }

  public func setRole(_ role: Domain.RoomMember.Role, userId: String, roomId: String)
    async throws(RoomDetailsError)
  {
    let room = try await room(roomId)
    do {
      try await room.updatePowerLevelsForUsers(
        updates: [UserPowerLevelUpdate(userId: userId, powerLevel: Self.powerLevel(of: role))])
    } catch {
      throw .requestFailed
    }
  }

  public func setJoinRule(_ rule: RoomDetails.JoinRule, roomId: String)
    async throws(RoomDetailsError)
  {
    let room = try await room(roomId)
    let sdkRule: JoinRule =
      switch rule {
      case .invite: .invite
      case .knock: .knock
      case .public: .public
      }
    do { try await room.updateJoinRules(newRule: sdkRule) } catch { throw .requestFailed }
  }

  public func setHistoryVisibility(
    _ visibility: RoomDetails.HistoryVisibility, roomId: String
  ) async throws(RoomDetailsError) {
    guard let sdkVisibility = Self.sdkHistoryVisibility(visibility) else { throw .requestFailed }
    let room = try await room(roomId)
    do { try await room.updateHistoryVisibility(visibility: sdkVisibility) } catch {
      throw .requestFailed
    }
  }

  static func historyVisibility(_ visibility: RoomHistoryVisibility)
    -> RoomDetails.HistoryVisibility
  {
    switch visibility {
    case .joined: .joined
    case .invited: .invited
    case .shared: .shared
    case .worldReadable: .worldReadable
    case .custom(let value): .unknown(value)
    }
  }

  static func sdkHistoryVisibility(_ visibility: RoomDetails.HistoryVisibility)
    -> RoomHistoryVisibility?
  {
    switch visibility {
    case .joined: .joined
    case .invited: .invited
    case .shared: .shared
    case .worldReadable: .worldReadable
    case .unknown: nil
    }
  }

  public func enableEncryption(roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do { try await room.enableEncryption() } catch { throw .requestFailed }
  }

  /// The power level of a role, as Matrix clients use them: 100 admin, 50 moderator, 0 member.
  static func powerLevel(of role: Domain.RoomMember.Role) -> Int64 {
    switch role {
    case .creator, .administrator: 100
    case .moderator: 50
    case .user: 0
    }
  }

  /// The roles a user of `ownLevel` may give: never above their own.
  static func assignableRoles(ownLevel: Int64) -> [Domain.RoomMember.Role] {
    [.user, .moderator, .administrator].filter { powerLevel(of: $0) <= ownLevel }
  }

  static func joinRule(_ rule: JoinRule?) -> RoomDetails.JoinRule? {
    switch rule {
    case .invite: .invite
    case .knock: .knock
    case .public: .public
    default: nil
    }
  }

  /// A power level as a number; a room creator's (room version 12) is above every other.
  static func level(_ powerLevel: PowerLevel) -> Int64 {
    switch powerLevel {
    case .infinite: .max
    case .value(let value): value
    }
  }

  static func role(_ role: RoomMemberRole) -> Domain.RoomMember.Role {
    switch role {
    case .creator: .creator
    case .administrator: .administrator
    case .moderator: .moderator
    case .user: .user
    }
  }

  /// The invitations go out together: a homeserver answers an invitation to another server only once that server
  /// does, which can take minutes (twake-on-matrix #3262), and one slow or failing person must not hold the others.
  @discardableResult
  public func invite(userIds: [String], roomId: String) async throws(RoomDetailsError) -> [String] {
    let room = try await room(roomId)
    let failed = await withTaskGroup(of: String?.self) { group in
      for userId in userIds {
        group.addTask {
          do {
            try await room.inviteUserById(userId: userId)
            return nil
          } catch {
            DebugLog.failure("inviteUserById", error)
            return userId
          }
        }
      }
      var failed: Set<String> = []
      for await userId in group { if let userId { failed.insert(userId) } }
      return failed
    }
    return userIds.filter(failed.contains)
  }

  public func statusMessage(of userId: String) async -> String? {
    guard let client = await clientProxy(),
      let request = ClientServerRequest.make(
        client: client.client, path: "presence/\(ClientServerRequest.encode(userId))/status"),
      let object = await ClientServerRequest.object(request)
    else { return nil }
    return (object["status_msg"] as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  public func presence(of userId: String) async -> Presence? {
    await presenceStore.presence(of: userId, freshness: PresenceStore.standardFreshness)
  }

  public func presence(of userId: String, freshness: Duration) async -> Presence? {
    await presenceStore.presence(of: userId, freshness: freshness)
  }

  public func roomsInCommon(with userId: String) async -> [RoomInCommon] {
    guard let client = await clientProxy() else { return [] }
    let joined = client.client.rooms().filter { $0.membership() == .joined }.map { $0.id() }
    let endpoint = MutualRoomsEndpoint.advertised(
      in: await capabilities?.current().unstableFeatures ?? [])
    return await mutualRooms.rooms(
      with: userId, joined: joined, supported: endpoint != nil,
      request: { await self.mutualRooms(of: userId, client: client, endpoint: endpoint) },
      scan: { await self.scanRoomsInCommon(with: userId, client: client) })
  }

  private func mutualRooms(
    of userId: String, client: ClientProxy, endpoint: MutualRoomsEndpoint?
  ) async -> [RoomInCommon]? {
    guard let endpoint,
      let ids = await mutualRoomIds(of: userId, client: client, endpoint: endpoint)
    else { return nil }
    var candidates: [MutualRoomCandidate] = []
    for id in ids {
      guard let room = try? client.client.getRoom(roomId: id) else { continue }
      let info = try? await room.roomInfo()
      let isDirect = await room.isDirect()
      candidates.append(
        MutualRoomCandidate(
          room: RoomInCommon(
            id: id, name: RoomSummaryMapper.name(room.displayName()),
            avatar: info.flatMap(RoomSummaryMapper.avatar(of:))),
          isDirect: isDirect, isSpace: room.isSpace(), isJoined: room.membership() == .joined,
          memberJoined: true))
    }
    return MutualRoomScan.common(candidates)
  }

  private func mutualRoomIds(
    of userId: String, client: ClientProxy, endpoint: MutualRoomsEndpoint
  ) async -> [String]? {
    var ids: [String] = []
    var from: String?
    repeat {
      let query =
        "user_id=\(ClientServerRequest.encode(userId))"
        + (from.map { "&from=\(ClientServerRequest.encode($0))" } ?? "")
      guard
        let request = ClientServerRequest.make(
          client: client.client, path: endpoint.path + "?" + query, version: endpoint.version),
        let (status, data) = await ClientServerRequest.answer(request), status == 200,
        let page = MutualRoomsResponse.roomIds(in: data)
      else { return nil }
      ids += page
      let next = MutualRoomsResponse.nextBatch(in: data)
      from = next == from ? nil : next
    } while from != nil
    return ids
  }

  private func scanRoomsInCommon(with userId: String, client: ClientProxy) async -> [RoomInCommon] {
    let rooms = client.client.rooms().filter { $0.membership() == .joined }
    return await withTaskGroup(of: RoomInCommon?.self) { group in
      var index = 0
      while index < min(MutualRoomsLookup.scanWidth, rooms.count) {
        let room = rooms[index]
        index += 1
        group.addTask { await self.roomInCommon(room, userId: userId) }
      }
      var found: [RoomInCommon] = []
      for await match in group {
        if let match { found.append(match) }
        if index < rooms.count {
          let room = rooms[index]
          index += 1
          group.addTask { await self.roomInCommon(room, userId: userId) }
        }
      }
      return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
  }

  private func roomInCommon(_ room: Room, userId: String) async -> RoomInCommon? {
    guard !(await room.isDirect()), !room.isSpace(),
      let member = try? await room.member(userId: userId), member.membership == .join
    else { return nil }
    let info = try? await room.roomInfo()
    return RoomInCommon(
      id: room.id(), name: RoomSummaryMapper.name(room.displayName()),
      avatar: info.flatMap(RoomSummaryMapper.avatar(of:)))
  }

  public func changes(roomId: String) async -> AsyncStream<RoomChange> {
    guard let room = try? await room(roomId) else { return AsyncStream { $0.finish() } }
    let (stream, continuation) = AsyncStream<RoomChange>.makeStream()
    let info = room.subscribeToRoomInfoUpdates(
      listener: RoomInfoChanges { continuation.yield($0) })
    let members = room.subscribeToMembersUpdates(
      listener: MembersChanges { continuation.yield(.members) })
    continuation.onTermination = { _ in
      info.cancel()
      members.cancel()
    }
    return stream
  }

  func room(_ roomId: String) async throws(RoomDetailsError) -> Room {
    guard let client = await clientProxy() else { throw .notSignedIn }
    guard let room = try? client.client.getRoom(roomId: roomId) else { throw .roomNotFound }
    return room
  }
}

struct RoomMemberTally: Equatable, Sendable {
  let joined: UInt64
  let invited: UInt64
  let levels: [String: Int64]

  func changes(since previous: RoomMemberTally?) -> [RoomChange] {
    guard let previous, previous != self else { return [.info] }
    return [.members, .info]
  }
}

private final class RoomInfoChanges: RoomInfoListener {
  private let previous = Mutex<RoomMemberTally?>(nil)
  private let onChange: @Sendable (RoomChange) -> Void

  init(onChange: @escaping @Sendable (RoomChange) -> Void) {
    self.onChange = onChange
  }

  func call(roomInfo: RoomInfo) {
    let tally = RoomMemberTally(
      joined: roomInfo.joinedMembersCount, invited: roomInfo.invitedMembersCount,
      levels: roomInfo.powerLevels?.userPowerLevels() ?? [:])
    let before = previous.withLock { previous in
      defer { previous = tally }
      return previous
    }
    tally.changes(since: before).forEach(onChange)
  }
}

private final class MembersChanges: RoomMembersUpdatesListener {
  private let onChange: @Sendable () -> Void

  init(onChange: @escaping @Sendable () -> Void) {
    self.onChange = onChange
  }

  func onUpdate() { onChange() }
}
