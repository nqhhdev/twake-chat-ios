import Domain
import Foundation
import Observation

@MainActor @Observable
public final class RoomRolesViewModel {
  public enum State: Equatable {
    case loading
    case loaded(RoomRoles)
    case failed
  }

  public struct Holder: Equatable, Identifiable {
    public let member: RoomMember
    public let level: Int64
    public let canChange: Bool
    public var id: String { member.id }
  }

  public struct ResetPlan: Equatable {
    public let changes: [RoomRolesChange]
    public let skipped: [PermissionAction]
  }

  public private(set) var state: State = .loading
  public private(set) var isSaving = false
  public private(set) var errorMessage: String?
  public private(set) var conflicts: [RoomRolesChange] = []
  public var selfDemotionLevel: Int64?
  private var draft: [RoomRolesChange.Target: Int64] = [:]

  public let members: [RoomMember]
  @ObservationIgnored private let repository: any RoomDetailsRepository
  @ObservationIgnored private let roomId: String

  public init(repository: any RoomDetailsRepository, roomId: String, members: [RoomMember]) {
    self.repository = repository
    self.roomId = roomId
    self.members = members
  }

  public func load() async {
    if case .loaded = state { return }
    state = .loading
    do {
      state = .loaded(try await repository.roles(roomId: roomId))
    } catch {
      state = .failed
    }
  }

  public var roles: RoomRoles? {
    if case .loaded(let roles) = state { roles } else { nil }
  }

  public var canEdit: Bool { roles?.canChangeRoles ?? false }

  public func level(_ target: RoomRolesChange.Target) -> Int64 {
    draft[target] ?? roles?.level(target) ?? RoomRoles.everyoneLevel
  }

  public var changes: [RoomRolesChange] {
    guard let roles else { return [] }
    return draft.map {
      RoomRolesChange(target: $0.key, from: roles.level($0.key), to: $0.value)
    }
    .filter { $0.from != $0.to }
    .sorted { Self.order($0.target) < Self.order($1.target) }
  }

  private static func order(_ target: RoomRolesChange.Target) -> String {
    switch target {
    case .action(let action):
      "0\(PermissionAction.allCases.firstIndex(of: action) ?? 0)"
    case .member(let userId): "1\(userId)"
    }
  }

  public var problem: RoomRolesProblem? { roles?.problem(with: changes) }

  public var canSave: Bool {
    !isSaving && !changes.isEmpty && problem == nil && conflicts.isEmpty
  }

  public func set(_ level: Int64, for target: RoomRolesChange.Target) {
    guard let roles, roles.canChange(target), level <= roles.ownLevel else { return }
    errorMessage = nil
    draft[target] = level == roles.level(target) ? nil : level
  }

  public func options(for target: RoomRolesChange.Target) -> [Int64] {
    guard let roles else { return [] }
    let named = [
      RoomRoles.everyoneLevel, RoomRoles.moderatorLevel, RoomRoles.administratorLevel,
    ].filter { $0 <= roles.ownLevel }
    return Array(Set(named + [roles.level(target), level(target)])).sorted()
  }

  public var administrators: [Holder] {
    holders { $0 >= RoomRoles.administratorLevel }
  }

  public var moderators: [Holder] {
    holders { $0 >= RoomRoles.moderatorLevel && $0 < RoomRoles.administratorLevel }
  }

  private func holders(_ matches: (Int64) -> Bool) -> [Holder] {
    guard let roles else { return [] }
    return members.compactMap { member -> Holder? in
      let level = self.level(.member(member.id))
      guard matches(level) else { return nil }
      return Holder(member: member, level: level, canChange: roles.canChange(.member(member.id)))
    }
  }

  public func candidates(for level: Int64) -> [RoomMember] {
    guard let roles, level <= roles.ownLevel else { return [] }
    return members.filter {
      $0.membership == .joined && roles.canChange(.member($0.id))
        && self.level(.member($0.id)) < level
    }
  }

  public func promote(_ userIds: Set<String>, to level: Int64) {
    for userId in userIds { set(level, for: .member(userId)) }
  }

  public var promotesToOwnLevel: Bool {
    guard let roles else { return false }
    return changes.contains {
      if case .member(let userId) = $0.target {
        userId != roles.context.ownUserId && $0.to >= roles.ownLevel
      } else {
        false
      }
    }
  }

  public func demote(_ userId: String, to level: Int64) {
    if userId == roles?.context.ownUserId {
      selfDemotionLevel = level
    } else {
      set(level, for: .member(userId))
    }
  }

  public func confirmSelfDemotion(_ level: Int64) {
    selfDemotionLevel = nil
    guard let roles else { return }
    let target = RoomRolesChange.Target.member(roles.context.ownUserId)
    let after = roles.applying(
      changes.filter { $0.target != target } + [
        RoomRolesChange(target: target, from: roles.level(target), to: level)
      ])
    if !after.hasRoleManager {
      errorMessage = Self.message(for: .lastAdministrator)
      return
    }
    set(level, for: target)
  }

  public func resetPlan() -> ResetPlan {
    guard let roles else { return ResetPlan(changes: [], skipped: []) }
    var changes: [RoomRolesChange] = []
    var skipped: [PermissionAction] = []
    for action in roles.offeredActions {
      let target = RoomRolesChange.Target.action(action)
      let wanted = action.defaultLevel
      guard level(target) != wanted else { continue }
      if roles.canChange(target), wanted <= roles.ownLevel {
        changes.append(RoomRolesChange(target: target, from: level(target), to: wanted))
      } else {
        skipped.append(action)
      }
    }
    return ResetPlan(changes: changes, skipped: skipped)
  }

  public func reset() {
    for change in resetPlan().changes { set(change.to, for: change.target) }
  }

  public var hasUnsavedChanges: Bool { !changes.isEmpty }

  public func save() async {
    guard canSave else { return }
    isSaving = true
    defer { isSaving = false }
    errorMessage = nil
    let attempted = changes
    do {
      switch try await repository.applyRoles(attempted, roomId: roomId) {
      case .saved(let roles):
        state = .loaded(roles)
        draft = [:]
      case .changedMeanwhile(let roles, let changed):
        state = .loaded(roles)
        conflicts = changed
      }
    } catch {
      errorMessage = Self.message(for: error)
      switch error {
      case .refused, .rejected: await reload(after: attempted)
      case .unreadable, .failed: break
      }
    }
  }

  private func reload(after attempted: [RoomRolesChange]) async {
    guard let fresh = try? await repository.roles(roomId: roomId) else { return }
    state = .loaded(fresh)
    conflicts = fresh.rebase(attempted).conflicts
    if conflicts.isEmpty, let dropped = dropDisallowed() { errorMessage = dropped }
  }

  private func dropDisallowed() -> String? {
    guard let roles else { return nil }
    let dropped = changes.filter { !roles.canChange($0.target) || $0.to > roles.ownLevel }
    guard !dropped.isEmpty else { return nil }
    for change in dropped { draft[change.target] = nil }
    let names = dropped.map { name(of: $0.target) }.formatted()
    return localized("Dropped, these now need a higher role than yours: \(names)")
  }

  func name(of target: RoomRolesChange.Target) -> String {
    switch target {
    case .action(let action): Self.title(action)
    case .member(let userId): members.first { $0.id == userId }?.name ?? userId
    }
  }

  static func title(_ action: PermissionAction) -> String {
    switch action {
    case .sendMessages: localized("Send messages")
    case .invite: localized("Invite people")
    case .kick: localized("Remove people")
    case .ban: localized("Ban people")
    case .redact: localized("Remove others' messages")
    case .roomName: localized("Change the name")
    case .roomAvatar: localized("Change the picture")
    case .roomTopic: localized("Change the description")
    case .pin: localized("Pin messages")
    case .calls: localized("Start and join calls")
    }
  }

  public var sendingNotes: [String] {
    guard let roles, !roles.context.isBroadcastChannel else { return [] }
    let after = roles.applying(changes)
    guard after.level(.sendMessages) > after.usersDefault else { return [] }
    return [
      localized("People below this role cannot send messages."),
      after.reactionLevel > after.usersDefault
        ? localized("They cannot react either.") : localized("They can still react."),
      after.redactionLevel > after.usersDefault
        ? localized("They cannot delete their own messages.")
        : localized("They can still delete their own messages."),
    ]
  }

  public func keepMine() async {
    conflicts = []
    let dropped = dropDisallowed()
    await save()
    if let dropped, errorMessage == nil { errorMessage = dropped }
  }

  public func keepTheirs() {
    for conflict in conflicts { draft[conflict.target] = nil }
    conflicts = []
  }

  static func message(for error: RoomRolesError) -> String {
    switch error {
    case .unreadable:
      localized("Could not read the current permissions, so nothing was changed.")
    case .rejected(let problem): message(for: problem)
    case .refused:
      localized("The server refused the change. Your choices are still here.")
    case .failed:
      localized("Could not save. Check your connection and try again.")
    }
  }

  static func message(for problem: RoomRolesProblem) -> String {
    switch problem {
    case .notAllowed: localized("You can no longer change roles and permissions.")
    case .aboveOwnLevel:
      localized("This needs a higher role than yours.")
    case .lastAdministrator:
      localized("Someone else must be able to change roles first.")
    }
  }
}
