import Domain
import Foundation

public struct UnreadState: Equatable, Sendable {
  public internal(set) var position: ReadPosition?
  public internal(set) var openedAt = Date.distantPast
  public internal(set) var firstEventId: String?
  public internal(set) var isBeyondLoaded = false
  public internal(set) var count = 0
  public internal(set) var isUnreached = false
  var savedEventId: String?
  var savedOffset: Double = 0
}

enum PlaceSeek {
  case off, armed, seeking
}

extension RoomViewModel {
  static let unreadDividerId = "new-messages-divider"
  static let maxPagesToFirstUnread = 3
  static let maxPagesToSavedPlace = 20
  static let shownUnreadLimit = 99

  func prepareUnread() async {
    if placeSeek == .seeking, unread.savedEventId != nil { keepsStoredPlace = true }
    placeSeek = .off
    guard capturesReadPosition else { return }
    let position = await repository.readPosition()
    capturesReadPosition = false
    if isLeft {
      isLeft = false
      didRestoreScroll = false
      restoreTarget = nil
    }
    sentReceipts = false
    keepsStoredPlace = false
    isPlacingRestore = false
    unread = UnreadState(position: position, openedAt: now())
    if case .message(let eventId, let offset) = scrollMemory?.position(ofRoom: roomId) {
      unread.savedEventId = eventId
      unread.savedOffset = offset
    }
    let isRestoring = unread.savedEventId != nil
    let isBehind = position?.isAllRead == false
    guard pendingEventId == nil, !didRestoreScroll, isRestoring || isBehind else { return }
    if case .loaded = state {
      isTimelineShown = false
      state = .loading
    }
    if !isRestoring { holdForUnread() }
  }

  private func holdForUnread() {
    guard unread.position?.isOffline != true else { return }
    isHoldingForUnread = true
    placeSeek = .armed
    unreadDeadline = Task { [weak self] in
      guard let self else { return }
      await waitForUnreadLimit(unreadHoldLimit)
      guard !Task.isCancelled else { return }
      releaseUnreadHold()
    }
  }

  func receive(_ list: [TimelineItem]) {
    if place != nil {
      noteLive(list)
      takePendingJump(in: list)
      return
    }
    noteStart(in: list)
    holdForSavedPlace(in: list)
    guard isHoldingForUnread else {
      show(list)
      if placeSeek == .seeking, !list.isEmpty { startPaging() }
      return
    }
    heldItems = list
    rowsGeneration += 1
    resumeRowWaiters()
    if reachesPlace(list) {
      releaseUnreadHold()
    } else if !list.isEmpty {
      startPaging()
    }
  }

  private func startPaging() {
    guard unreadPaging == nil else { return }
    unreadPaging = Task { [weak self] in await self?.pageToUnread() }
  }

  private func holdForSavedPlace(in list: [TimelineItem]) {
    guard unread.savedEventId != nil, !isHoldingForUnread, !didRestoreScroll, placeSeek != .seeking,
      pendingEventId == nil, !reachedStart, !reachesPlace(list)
    else { return }
    holdForUnread()
  }

  private func reachesPlace(_ list: [TimelineItem]) -> Bool {
    if let saved = unread.savedEventId {
      return display().visible(list).contains { item in
        if case .message(let message) = item.kind { message.eventId == saved } else { false }
      }
    }
    guard let position = unread.position else { return false }
    return readBoundary(of: position, in: list) != nil
  }

  func releaseUnreadHold() {
    guard isHoldingForUnread else { return }
    let held = heldItems
    endHold()
    if placeSeek == .armed {
      placeSeek = held.map { reachesPlace($0) } == true ? .off : .seeking
    }
    if placeSeek != .seeking { unreadPaging?.cancel() }
    if let held { show(held) }
    if placeSeek != .seeking, unread.savedEventId == nil || held?.isEmpty == false {
      didRestoreScroll = true
    }
  }

  private func endHold() {
    isHoldingForUnread = false
    heldItems = nil
    unreadDeadline?.cancel()
    unreadDeadline = nil
  }

  func stopUnreadHold() {
    endHold()
    unreadPaging?.cancel()
    unreadPaging = nil
    seekDeadline?.cancel()
    seekDeadline = nil
  }

  func seekPlace(in list: [TimelineItem]) {
    guard placeSeek == .seeking, !list.isEmpty else { return }
    if let saved = unread.savedEventId {
      if let row = rowId(containingEvent: saved) {
        restore(row, offset: unread.savedOffset)
        holdReadReceiptForNewMessages()
        endPlaceSeek()
        return
      }
    } else if rows.contains(where: { $0.id == Self.unreadDividerId }) {
      unreadTarget = Self.unreadDividerId
      endPlaceSeek()
      return
    } else if reachesPlace(list) {
      endPlaceSeek()
      return
    }
    guard seekDeadline == nil else { return }
    seekDeadline = Task { [weak self] in
      guard let self else { return }
      await waitForSeekLimit(seekLimit)
      guard !Task.isCancelled else { return }
      endPlaceSeek(keepingStored: true)
    }
  }

  func endPlaceSeek(keepingStored: Bool = false) {
    let wasSeeking = placeSeek == .seeking
    placeSeek = .off
    seekDeadline?.cancel()
    seekDeadline = nil
    guard wasSeeking else { return }
    unreadPaging?.cancel()
    didRestoreScroll = true
    if keepingStored, unread.savedEventId != nil {
      keepsStoredPlace = true
      if rows.contains(where: { $0.id == Self.unreadDividerId }) {
        unreadTarget = Self.unreadDividerId
      }
    }
    scheduleMarkRead()
  }

  func readerChose() {
    keepsStoredPlace = false
    isPlacingRestore = false
    endPlaceSeek()
  }

  private func pageToUnread() async {
    let limit =
      unread.savedEventId == nil ? Self.maxPagesToFirstUnread : Self.maxPagesToSavedPlace
    var pages = 0
    while pages < limit, isHoldingForUnread || placeSeek == .seeking, !reachedStart,
      !Task.isCancelled
    {
      let generation = rowsGeneration
      if !isLoadingOlder {
        guard await loadOlder() else { break }
        pages += 1
      }
      await waitForRows(after: generation, upTo: .milliseconds(500))
    }
    guard !Task.isCancelled else { return }
    if unread.savedEventId != nil, isHoldingForUnread { placeSeek = .off }
    releaseUnreadHold()
  }

  func updateUnread(in items: [TimelineItem]) {
    guard let position = unread.position else { return }
    var next = unread
    if next.firstEventId == nil {
      let boundary = readBoundary(of: position, in: items)
      if let boundary {
        let first = items[boundary...].first { wasUnread($0, at: next.openedAt) }
        next.firstEventId = first.flatMap { Self.eventId(of: $0) }
      }
      next.isBeyondLoaded =
        boundary == nil && !reachedStart && !position.isAllRead && position.readAt != nil
        && items.contains { wasUnread($0, at: next.openedAt) }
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
    if threadRootId == nil, !sentReceipts, !position.isAllRead,
      let marker = items.firstIndex(where: { $0.kind == .readMarker })
    {
      return marker + 1
    }
    guard let readAt = position.readAt else { return nil }
    let reachesPast =
      threadRootId == nil || reachedStart
      || items.contains { Self.date(of: $0).map { $0 > readAt } ?? false }
    guard reachesPast else { return nil }
    return items.lastIndex { Self.date(of: $0).map { $0 <= readAt } ?? false }.map { $0 + 1 }
  }

  private static func date(of item: TimelineItem) -> Date? {
    if case .message(let message) = item.kind { message.date } else { nil }
  }

  private func wasUnread(_ item: TimelineItem, at openedAt: Date) -> Bool {
    isUnread(item) && Self.date(of: item).map { $0 <= openedAt } ?? false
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

  var unreachedCount: Int { unread.isUnreached ? unread.count : 0 }

  func holdReadReceiptForNewMessages() {
    guard unread.position?.isAllRead == false, unread.isBeyondLoaded || unread.count > 0 else {
      return
    }
    unread.isUnreached = true
  }

  func reachedLatest() {
    guard unread.isUnreached else { return }
    unread.isUnreached = false
    scheduleMarkRead()
  }

  func restoreMissed() {
    isPlacingRestore = false
    if unread.savedEventId != nil { keepsStoredPlace = true }
  }

  func restoreSettled(isAtBottom: Bool) {
    isPlacingRestore = false
    guard isAtBottom, place == nil else { return }
    reachedLatest()
  }

  var unreadPillTitle: String {
    if unread.isBeyondLoaded { return localized("New messages") }
    return unread.count > Self.shownUnreadLimit
      ? localized("99+ new messages") : localized("\(unread.count) new messages")
  }

  func showsUnreadPill(isDividerAbove: Bool) -> Bool {
    place == nil && (unread.isBeyondLoaded || (unread.count > 0 && isDividerAbove))
  }

  private func showUnreadPlace() async -> Bool {
    guard unread.isBeyondLoaded, let position = unread.position else { return false }
    jumpSequence += 1
    let jump = jumpSequence
    guard await showPlace(around: position.eventId, jump: jump) == .shown else {
      return jump != jumpSequence
    }
    guard case .loaded(let items) = state,
      let boundary = readBoundary(of: position, in: items),
      let first = items[boundary...].first(where: { wasUnread($0, at: unread.openedAt) })
    else {
      await returnToLive()
      return false
    }
    unread.firstEventId = Self.eventId(of: first)
    unread.isBeyondLoaded = false
    rebuildRows()
    unreadTarget = Self.unreadDividerId
    return true
  }

  func readerMoved() {
    unreadVisit += 1
    readerChose()
    if !readerTouched { readerTouched = true }
  }

  func showFirstUnread() async {
    guard !isFindingUnread else { return }
    isFindingUnread = true
    defer { isFindingUnread = false }
    readerChose()
    if await showUnreadPlace() { return }
    let visit = unreadVisit
    var pages = 0
    while unread.isBeyondLoaded, !reachedStart, pages < Self.maxPagesToFind {
      let generation = rowsGeneration
      if !isLoadingOlder {
        guard await loadOlder() else { break }
        pages += 1
      }
      await waitForRows(after: generation, upTo: .seconds(1))
      guard visit == unreadVisit else { return }
    }
    guard visit == unreadVisit else { return }
    if rows.contains(where: { $0.id == Self.unreadDividerId }) {
      unreadTarget = Self.unreadDividerId
    } else {
      showToast(localized("Could not find that message"))
    }
  }
}
