import Domain
import Foundation
import MatrixRustSDK

actor IndexRecorder {
  static let memoryLimit = 4096

  private let index: MessageIndex
  private let limit: Int
  private(set) var recorded: [String: String] = [:]
  private var pendingEntries: [String: MessageIndex.Entry] = [:]
  private var pendingRemovals: Set<String> = []

  init(index: MessageIndex, limit: Int = memoryLimit) {
    self.index = index
    self.limit = limit
  }

  func record(roomId: String, items: [Domain.TimelineItem]) async {
    let (entries, redacted) = MessageIndex.entries(roomId: roomId, items: items)
    for entry in entries {
      pendingRemovals.remove(entry.eventId)
      pendingEntries[entry.eventId] = recorded[entry.eventId] == entry.text ? nil : entry
    }
    for eventId in redacted {
      pendingEntries[eventId] = nil
      if recorded[eventId] != "" { pendingRemovals.insert(eventId) }
    }
    let changed = Array(pendingEntries.values)
    if !changed.isEmpty, await index.record(changed) {
      for entry in changed {
        remember(entry.text, of: entry.eventId)
        if pendingEntries[entry.eventId] == entry { pendingEntries[entry.eventId] = nil }
      }
    }
    let removed = Array(pendingRemovals)
    if !removed.isEmpty, await index.remove(eventIds: removed) {
      for eventId in removed {
        remember("", of: eventId)
        pendingRemovals.remove(eventId)
      }
    }
    if pendingEntries.count > limit { pendingEntries.removeAll() }
  }

  private func remember(_ text: String, of eventId: String) {
    if recorded.count >= limit, recorded[eventId] == nil { recorded.removeAll() }
    recorded[eventId] = text
  }
}
final class SendHandles: @unchecked Sendable {
  private let lock = NSLock()
  private var handles: [String: SendHandle] = [:]

  func note(_ item: MatrixRustSDK.TimelineItem) {
    guard let event = item.asEvent(), event.isOwn,
      case .transactionId(let id) = event.eventOrTransactionId,
      case .sendingFailed = event.localSendState,
      let handle = event.lazyProvider.getSendHandle()
    else { return }
    lock.withLock { handles[id] = handle }
  }

  func handle(of transactionId: String) -> SendHandle? {
    lock.withLock { handles[transactionId] }
  }
}

final class DiffListener: TimelineListener {
  private let diffs: AsyncStream<[TimelineDiff]>.Continuation

  init(_ diffs: AsyncStream<[TimelineDiff]>.Continuation) {
    self.diffs = diffs
  }

  func onUpdate(diff: [TimelineDiff]) {
    diffs.yield(diff)
  }
}

struct IdentityChange: Sendable {
  let userId: String
  let kind: IdentityWarning.Kind?
}

extension IdentityChange {
  init(_ change: IdentityStatusChange) {
    userId = change.userId
    kind =
      switch change.changedTo {
      case .pinViolation: .changed
      case .verificationViolation: .verifiedChanged
      default: nil
      }
  }
}

actor IdentityStates {
  private var violations: [String: IdentityWarning.Kind] = [:]

  func apply(_ changes: [IdentityChange]) -> [String: IdentityWarning.Kind] {
    for change in changes {
      violations[change.userId] = change.kind
    }
    return violations
  }
}

final class IdentityListener: IdentityStatusChangeListener {
  private let onChange: @Sendable ([IdentityChange]) -> Void

  init(_ onChange: @escaping @Sendable ([IdentityChange]) -> Void) {
    self.onChange = onChange
  }

  func call(identityStatusChange: [IdentityStatusChange]) {
    onChange(identityStatusChange.map(IdentityChange.init))
  }
}

final class TypingListener: TypingNotificationsListener {
  private let onChange: @Sendable ([String]) -> Void

  init(_ onChange: @escaping @Sendable ([String]) -> Void) {
    self.onChange = onChange
  }

  func call(typingUserIds: [String]) {
    onChange(typingUserIds)
  }
}

extension MemberNames {
  init(room: Room, keeping client: ClientProxy) {
    self.init { [client] userId in
      defer { withExtendedLifetime(client) {} }
      return (try? await room.memberDisplayName(userId: userId)) ?? nil
    }
  }
}

extension OrderedFeed where Payload == [String] {
  static func typing(
    excluding ownUserId: String?, names: MemberNames,
    _ yield: @escaping @Sendable ([String]) -> Void
  ) -> OrderedFeed {
    OrderedFeed(keeping: .bufferingNewest(1)) { userIds in
      var typing: [String] = []
      for userId in userIds where userId != ownUserId {
        typing.append(await names.name(of: userId))
      }
      guard !Task.isCancelled else { return }
      yield(typing)
    }
  }
}

extension OrderedFeed where Payload == [IdentityChange] {
  static func identityWarnings(
    names: MemberNames, _ yield: @escaping @Sendable ([IdentityWarning]) -> Void
  ) -> OrderedFeed {
    let states = IdentityStates()
    return OrderedFeed(keeping: .unbounded) { changes in
      let current = await states.apply(changes)
      var warnings: [IdentityWarning] = []
      for (userId, kind) in current.sorted(by: { $0.key < $1.key }) {
        let name = await names.name(of: userId)
        warnings.append(IdentityWarning(userId: userId, name: name, kind: kind))
      }
      guard !Task.isCancelled else { return }
      yield(warnings)
    }
  }
}
