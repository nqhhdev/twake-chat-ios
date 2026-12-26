import Domain
import Foundation

/// A hand-written `RoomDetailsRepository` for tests (ADR 0010).
public final class FakeRoomDetailsRepository: RoomDetailsRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _details: Result<RoomDetails, RoomDetailsError> = .failure(.roomNotFound)
  private var _members: [RoomMember] = []
  private var _leaveResult: Result<Void, RoomDetailsError> = .success(())
  private var _leftRooms: [String] = []

  public init() {}

  public var roomMeetings: (any RoomMeetingsRepository)?

  private var _currentRoles: RoomRoles?
  private var _rolesError: RoomRolesError?
  private var _changedMeanwhile: (RoomRoles, [RoomRolesChange])?
  private var _appliedRoles: [[RoomRolesChange]] = []
  private var _rolesAfterRejection: RoomRoles?

  public var rolesAfterRejection: RoomRoles? {
    get { lock.withLock { _rolesAfterRejection } }
    set { lock.withLock { _rolesAfterRejection = newValue } }
  }

  public var currentRoles: RoomRoles? {
    get { lock.withLock { _currentRoles } }
    set { lock.withLock { _currentRoles = newValue } }
  }
  public var rolesError: RoomRolesError? {
    get { lock.withLock { _rolesError } }
    set { lock.withLock { _rolesError = newValue } }
  }
  public var changedMeanwhile: (RoomRoles, [RoomRolesChange])? {
    get { lock.withLock { _changedMeanwhile } }
    set { lock.withLock { _changedMeanwhile = newValue } }
  }
  public var appliedRoles: [[RoomRolesChange]] { lock.withLock { _appliedRoles } }

  public func roles(roomId: String) async throws(RoomRolesError) -> RoomRoles {
    guard let roles = currentRoles else { throw .unreadable }
    return roles
  }

  public func applyRoles(_ changes: [RoomRolesChange], roomId: String)
    async throws(RoomRolesError) -> RoomRolesSaveResult
  {
    lock.withLock { _appliedRoles.append(changes) }
    if let error = rolesError {
      if let next = rolesAfterRejection { currentRoles = next }
      throw error
    }
    if let (roles, conflicts) = changedMeanwhile { return .changedMeanwhile(roles, conflicts) }
    guard let roles = currentRoles else { throw .failed }
    return .saved(roles.applying(changes))
  }

  private var _reports: (any ReportRepository)?

  public var reports: (any ReportRepository)? {
    get { lock.withLock { _reports } }
    set { lock.withLock { _reports = newValue } }
  }

  private var _channel: ChannelSettings?
  private var _channelFails = false
  private var _channelChanges: [String] = []

  public var channel: ChannelSettings? {
    get { lock.withLock { _channel } }
    set { lock.withLock { _channel = newValue } }
  }
  public var channelFails: Bool {
    get { lock.withLock { _channelFails } }
    set { lock.withLock { _channelFails = newValue } }
  }
  public var channelChanges: [String] { lock.withLock { _channelChanges } }

  private var _publicPageReadFails = false

  public var publicPageReadFails: Bool {
    get { lock.withLock { _publicPageReadFails } }
    set { lock.withLock { _publicPageReadFails = newValue } }
  }

  public func channelSettings(roomId: String) async -> ChannelSettings? {
    var settings = channel
    if publicPageReadFails { settings?.publicPage?.isEnabled = nil }
    return settings
  }

  public func setGifs(_ enabled: Bool, roomId: String) async throws(RoomDetailsError) {
    let fails = lock.withLock {
      _channelChanges.append("gifs \(enabled)")
      return _channelFails
    }
    if fails { throw .requestFailed }
    lock.withLock {
      if let current = _channel {
        _channel = ChannelSettings(
          isOwner: current.isOwner, gifsEnabled: enabled, publicPage: current.publicPage)
      }
    }
  }

  public func setPublicPage(_ enabled: Bool, roomId: String) async throws(RoomDetailsError) {
    let fails = lock.withLock {
      _channelChanges.append("public page \(enabled)")
      return _channelFails
    }
    if fails { throw .requestFailed }
    lock.withLock { _channel?.publicPage?.isEnabled = enabled }
  }

  /// Fed by tests to report a room change, as the SDK does on a sync.
  public let roomChanges = AsyncStream<RoomChange>.makeStream()

  private var _changeReads = 0

  public var changeReads: Int { lock.withLock { _changeReads } }

  public func changes(roomId: String) async -> AsyncStream<RoomChange> {
    let source = ChangeSource(roomChanges.stream)
    return AsyncStream {
      self.lock.withLock { self._changeReads += 1 }
      return await source.next()
    }
  }

  private var _membersFail = false

  public var membersFail: Bool {
    get { lock.withLock { _membersFail } }
    set { lock.withLock { _membersFail = newValue } }
  }

  public var detailsResult: Result<RoomDetails, RoomDetailsError> {
    get { lock.withLock { _details } }
    set { lock.withLock { _details = newValue } }
  }

  public var members: [RoomMember] {
    get { lock.withLock { _members } }
    set { lock.withLock { _members = newValue } }
  }

  public var leaveResult: Result<Void, RoomDetailsError> {
    get { lock.withLock { _leaveResult } }
    set { lock.withLock { _leaveResult = newValue } }
  }

  public var leftRooms: [String] { lock.withLock { _leftRooms } }

  private var _detailsCalls = 0
  private var _beforeDetails: (@Sendable () async -> Void)?

  public var detailsCalls: Int { lock.withLock { _detailsCalls } }

  public var beforeDetails: (@Sendable () async -> Void)? {
    get { lock.withLock { _beforeDetails } }
    set { lock.withLock { _beforeDetails = newValue } }
  }

  public func details(roomId: String) async throws(RoomDetailsError) -> RoomDetails {
    lock.withLock { _detailsCalls += 1 }
    await beforeDetails?()
    return try detailsResult.get()
  }

  private var _membersCalls = 0
  private var _membersNoSyncCalls = 0
  private var _beforeMembers: (@Sendable () async -> Void)?

  public var membersCalls: Int { lock.withLock { _membersCalls } }
  public var membersNoSyncCalls: Int { lock.withLock { _membersNoSyncCalls } }

  public var beforeMembers: (@Sendable () async -> Void)? {
    get { lock.withLock { _beforeMembers } }
    set { lock.withLock { _beforeMembers = newValue } }
  }

  public func members(roomId: String) async throws(RoomDetailsError) -> [RoomMember] {
    let (read, gate) = lock.withLock {
      _membersCalls += 1
      return (_members, _beforeMembers)
    }
    await gate?()
    if membersFail { throw .requestFailed }
    return read
  }

  public func membersNoSync(roomId: String) async throws(RoomDetailsError) -> [RoomMember] {
    lock.withLock {
      _membersNoSyncCalls += 1
      return _members
    }
  }

  private var _mode: (NotificationMode, Bool) = (.allMessages, true)
  private var _setModeResult: Result<Void, RoomDetailsError> = .success(())

  public var setModeResult: Result<Void, RoomDetailsError> {
    get { lock.withLock { _setModeResult } }
    set { lock.withLock { _setModeResult = newValue } }
  }

  public var mode: (NotificationMode, Bool) { lock.withLock { _mode } }

  public func notificationMode(roomId: String) async throws(RoomDetailsError)
    -> (mode: NotificationMode, isDefault: Bool)
  {
    let current = mode
    return (current.0, current.1)
  }

  public func setNotificationMode(_ mode: NotificationMode?, roomId: String)
    async throws(RoomDetailsError)
  {
    try setModeResult.get()
    lock.withLock { _mode = mode.map { ($0, false) } ?? (.allMessages, true) }
  }

  private var _standings: [String: LeaveStanding] = [:]
  private var _unsent: [String: LeaveUnsent] = [:]
  private var _checkedRooms: [String] = []

  public var standings: [String: LeaveStanding] {
    get { lock.withLock { _standings } }
    set { lock.withLock { _standings = newValue } }
  }

  public var unsent: [String: LeaveUnsent] {
    get { lock.withLock { _unsent } }
    set { lock.withLock { _unsent = newValue } }
  }

  public var checkedRooms: [String] { lock.withLock { _checkedRooms } }

  public func leaveStanding(roomId: String) async -> LeaveStanding? {
    lock.withLock { _checkedRooms.append(roomId) }
    await standingGate?()
    return standings[roomId]
  }

  private var _standingGate: (@Sendable () async -> Void)?

  public var standingGate: (@Sendable () async -> Void)? {
    get { lock.withLock { _standingGate } }
    set { lock.withLock { _standingGate = newValue } }
  }

  public func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]? { unsent }

  public func scheduledCounts(in roomIds: [String]) async -> [String: Int]? { [:] }

  public func leave(roomId: String) async throws(RoomDetailsError) {
    lock.withLock { _leftRooms.append(roomId) }
    try leaveResult.get()
  }

  private var _changes: [String] = []
  private var _changeResult: Result<Void, RoomDetailsError> = .success(())

  /// "name …", "topic …" and "invite …" in order.
  public var changes: [String] { lock.withLock { _changes } }

  /// What rename, setTopic and invite throw, if anything.
  public var changeResult: Result<Void, RoomDetailsError> {
    get { lock.withLock { _changeResult } }
    set { lock.withLock { _changeResult = newValue } }
  }

  public func rename(_ name: String, roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock { _changes.append("name \(name)") }
  }

  public func setTopic(_ topic: String, roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock { _changes.append("topic \(topic)") }
  }

  @discardableResult
  public func invite(userIds: [String], roomId: String) async throws(RoomDetailsError) -> [String] {
    try changeResult.get()
    lock.withLock { _changes.append("invite \(userIds.joined(separator: ","))") }
    return []
  }

  public func setAvatar(_ picture: PictureUpload, roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock { _changes.append("avatar \(picture.width)x\(picture.height)") }
  }

  public func removeAvatar(roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock { _changes.append("remove avatar") }
  }

  public func remove(userId: String, roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock {
      _changes.append("remove \(userId)")
      _members.removeAll { $0.id == userId }
    }
  }

  private var _banned: [RoomMember] = []

  /// The people banned; banning moves a member here, unbanning drops them.
  public var bannedMembers: [RoomMember] {
    get { lock.withLock { _banned } }
    set { lock.withLock { _banned = newValue } }
  }

  public func ban(userId: String, roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock {
      _changes.append("ban \(userId)")
      if let member = _members.first(where: { $0.id == userId }) {
        _banned.append(
          RoomMember(id: member.id, displayName: member.displayName, membership: .banned))
      }
      _members.removeAll { $0.id == userId }
    }
  }

  public func banned(roomId: String) async throws(RoomDetailsError) -> [RoomMember] {
    bannedMembers
  }

  public func unban(userId: String, roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock {
      _changes.append("unban \(userId)")
      _banned.removeAll { $0.id == userId }
    }
  }

  public func setRole(_ role: RoomMember.Role, userId: String, roomId: String)
    async throws(RoomDetailsError)
  {
    try changeResult.get()
    lock.withLock { _changes.append("role \(userId) \(role)") }
  }

  public func setJoinRule(_ rule: RoomDetails.JoinRule, roomId: String)
    async throws(RoomDetailsError)
  {
    try changeResult.get()
    lock.withLock { _changes.append("join rule \(rule)") }
  }

  private var _publication: RoomPublication?
  private var _publicationReads = 0
  private var _publicationFails = false
  private var _duringWrite: (@Sendable () async -> Void)?

  public var publicationFails: Bool {
    get { lock.withLock { _publicationFails } }
    set { lock.withLock { _publicationFails = newValue } }
  }
  public var duringWrite: (@Sendable () async -> Void)? {
    get { lock.withLock { _duringWrite } }
    set { lock.withLock { _duringWrite = newValue } }
  }

  public var currentPublication: RoomPublication? {
    get { lock.withLock { _publication } }
    set { lock.withLock { _publication = newValue } }
  }
  public var publicationReads: Int { lock.withLock { _publicationReads } }

  public func publication(roomId: String) async throws(RoomDetailsError) -> RoomPublication? {
    if publicationFails { throw .requestFailed }
    return lock.withLock {
      _publicationReads += 1
      return _publication
    }
  }

  public func setListed(_ listed: Bool, roomId: String) async throws(RoomDetailsError) {
    await duringWrite?()
    try changeResult.get()
    lock.withLock {
      _changes.append("listed \(listed)")
      _publication?.listing = listed ? .listed : .unlisted
    }
  }

  public func setAddress(_ localPart: String?, roomId: String) async throws(RoomDetailsError) {
    await duringWrite?()
    try changeResult.get()
    lock.withLock {
      _changes.append("address \(localPart ?? "none")")
      let serverName = _publication?.serverName ?? ""
      let address = localPart.map { RoomAddress.alias(localPart: $0, serverName: serverName) }
      _publication?.address = address
    }
  }

  private var _spaceOffers: [SpaceAccessOffer] = []
  private var _allowedSpaces: [String] = []
  private var _isOpenToSpaces = false

  public var isOpenToSpaces: Bool {
    get { lock.withLock { _isOpenToSpaces } }
    set { lock.withLock { _isOpenToSpaces = newValue } }
  }

  public var spaceOffers: [SpaceAccessOffer] {
    get { lock.withLock { _spaceOffers } }
    set { lock.withLock { _spaceOffers = newValue } }
  }
  public var allowedSpaces: [String] { lock.withLock { _allowedSpaces } }

  public func spaceAccess(roomId: String) async -> RoomSpaceAccess {
    RoomSpaceAccess(offers: spaceOffers, isOpenToSpaces: isOpenToSpaces)
  }

  public func letSpaceMembersJoin(spaceId: String, roomId: String)
    async throws(RoomDetailsError)
  {
    try changeResult.get()
    lock.withLock {
      _allowedSpaces.append(spaceId)
      _spaceOffers.removeAll { $0.spaceId == spaceId }
    }
  }

  private var _beforeHistoryChange: (@Sendable () async -> Void)?

  public var beforeHistoryChange: (@Sendable () async -> Void)? {
    get { lock.withLock { _beforeHistoryChange } }
    set { lock.withLock { _beforeHistoryChange = newValue } }
  }

  public func setHistoryVisibility(
    _ visibility: RoomDetails.HistoryVisibility, roomId: String
  ) async throws(RoomDetailsError) {
    lock.withLock { _changes.append("history \(visibility)") }
    await beforeHistoryChange?()
    try changeResult.get()
  }

  public func enableEncryption(roomId: String) async throws(RoomDetailsError) {
    try changeResult.get()
    lock.withLock { _changes.append("encryption") }
  }

  private var _presence: Presence?
  private var _presenceCalls: [String] = []
  private var _presenceStore: PresenceStore?
  private var _presenceInstant: ContinuousClock.Instant?

  /// What `presence(of:)` answers.
  public var presence: Presence? {
    get { lock.withLock { _presence } }
    set { lock.withLock { _presence = newValue } }
  }

  /// User ids `presence(of:)` was called with, in order.
  public var presenceCalls: [String] { lock.withLock { _presenceCalls } }

  public var presenceStore: PresenceStore? {
    get { lock.withLock { _presenceStore } }
    set { lock.withLock { _presenceStore = newValue } }
  }

  public var presenceInstant: ContinuousClock.Instant? {
    get { lock.withLock { _presenceInstant } }
    set { lock.withLock { _presenceInstant = newValue } }
  }

  public func presence(of userId: String) async -> Presence? {
    if let store = lock.withLock({ _presenceStore }) {
      return await store.presence(of: userId, now: presenceInstant ?? .now)
    }
    lock.withLock { _presenceCalls.append(userId) }
    return presence
  }
}

private final class ChangeSource: @unchecked Sendable {
  private var iterator: AsyncStream<RoomChange>.Iterator

  init(_ stream: AsyncStream<RoomChange>) {
    iterator = stream.makeAsyncIterator()
  }

  func next() async -> RoomChange? { await iterator.next() }
}
