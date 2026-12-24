import Domain
import Foundation

public struct UnreadState: Equatable, Sendable {
  public internal(set) var position: ReadPosition?
  public internal(set) var firstEventId: String?
  public internal(set) var isBeyondLoaded = false
  public internal(set) var count = 0
}

extension RoomViewModel {
  static let unreadDividerId = "new-messages-divider"
  static let maxPagesToFirstUnread = 3
  static let shownUnreadLimit = 99

  func prepareUnread() async {
    guard capturesReadPosition else { return }
    capturesReadPosition = false
    let position = await repository.readPosition()
    sentReceipts = false
    unread = UnreadState(position: position)
    guard position != nil, pendingEventId == nil, !didRestoreScroll,
      scrollMemory?.position(ofRoom: roomId) == nil
    else { return }
    isHoldingForUnread = true
    unreadDeadline = Task { [weak self] in
      guard let self else { return }
      await waitForUnreadLimit(unreadHoldLimit)
      guard !Task.isCancelled else { return }
      releaseUnreadHold()
    }
  }

  func receive(_ list: [TimelineItem]) {
    noteStart(in: list)
    guard isHoldingForUnread else { return show(list) }
    heldItems = list
    rowsGeneration += 1
    resumeRowWaiters()
    if let position = unread.position, readBoundary(of: position, in: list) != nil {
      releaseUnreadHold()
    } else if !list.isEmpty, unreadPaging == nil {
      unreadPaging = Task { [weak self] in await self?.pageToUnread() }
    }
  }

  func releaseUnreadHold() {
    guard isHoldingForUnread else { return }
    let held = heldItems
    stopUnreadHold()
    if let held { show(held) }
    didRestoreScroll = true
  }

  func stopUnreadHold() {
    isHoldingForUnread = false
    heldItems = nil
    unreadDeadline?.cancel()
    unreadDeadline = nil
    unreadPaging?.cancel()
    unreadPaging = nil
  }

  private func pageToUnread() async {
    for _ in 0..<Self.maxPagesToFirstUnread {
      guard isHoldingForUnread, !reachedStart, !Task.isCancelled else { break }
      let generation = rowsGeneration
      guard await loadOlder() else { break }
      await waitForRows(after: generation, upTo: .milliseconds(500))
    }
    guard !Task.isCancelled else { return }
    releaseUnreadHold()
  }

  func updateUnread(in items: [TimelineItem]) {
    guard let position = unread.position else { return }
    var next = unread
    if next.firstEventId == nil {
      let boundary = readBoundary(of: position, in: items)
      next.isBeyondLoaded = boundary == nil && !reachedStart && items.contains(where: isUnread)
      if let boundary {
        let first = items[boundary...].first(where: isUnread)
        next.firstEventId = first.flatMap { Self.eventId(of: $0) }
      }
    }
    if let first = next.firstEventId {
      next.isBeyondLoaded = false
      let start = items.firstIndex { Self.eventId(of: $0) == first }
      next.count = start.map { items[$0...].count(where: isUnread) } ?? 0
    }
    if next != unread { unread = next }
  }

  private func readBoundary(of position: ReadPosition, in items: [TimelineItem]) -> Int? {
    if let index = items.lastIndex(where: { Self.eventId(of: $0) == position.eventId }) {
      return index + 1
    }
    if threadRootId == nil {
      guard !sentReceipts, let marker = items.firstIndex(where: { $0.kind == .readMarker }) else {
        return nil
      }
      return marker + 1
    }
    guard let readAt = position.readAt else { return nil }
    return items.lastIndex { item in
      if case .message(let message) = item.kind { message.date <= readAt } else { false }
    }.map { $0 + 1 }
  }

  private static func eventId(of item: TimelineItem) -> String? {
    if case .message(let message) = item.kind { message.eventId } else { item.eventId }
  }

  private func isUnread(_ item: TimelineItem) -> Bool {
    guard case .message(let message) = item.kind else { return false }
    return message.eventId != nil && !message.isOwn && message.body != .redacted
      && message.senderId != blockedUserId
  }

  func dividingUnread(_ items: [TimelineItem]) -> [TimelineItem] {
    var divided = items.filter { $0.kind != .readMarker }
    if let first = unread.firstEventId,
      let index = divided.firstIndex(where: { Self.eventId(of: $0) == first })
    {
      divided.insert(TimelineItem(id: Self.unreadDividerId, kind: .readMarker), at: index)
    }
    return divided
  }

  var unreadPillTitle: String {
    if unread.isBeyondLoaded { return localized("New messages") }
    return unread.count > Self.shownUnreadLimit
      ? localized("99+ new messages") : localized("\(unread.count) new messages")
  }

  func showsUnreadPill(isDividerAbove: Bool) -> Bool {
    unread.isBeyondLoaded || (unread.count > 0 && isDividerAbove)
  }

  func showFirstUnread() async {
    guard !isFindingUnread else { return }
    isFindingUnread = true
    defer { isFindingUnread = false }
    var pages = 0
    while unread.isBeyondLoaded, !reachedStart, pages < Self.maxPagesToFind {
      let generation = rowsGeneration
      guard await loadOlder() else { break }
      pages += 1
      await waitForRows(after: generation, upTo: .seconds(1))
    }
    if rows.contains(where: { $0.id == Self.unreadDividerId }) {
      unreadTarget = Self.unreadDividerId
    } else {
      showToast(localized("Could not find that message"))
    }
  }
}
