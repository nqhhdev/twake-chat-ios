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

extension RoomViewModel {
  static let unreadDividerId = "new-messages-divider"
  static let maxPagesToFirstUnread = 3
  static let maxPagesToSavedPlace = 20
  static let maxLostPlaceSeeks = 3
  static let shownUnreadLimit = 99

  func beginOpening() -> TimelineScrollMemory.Position? {
    if isLeft {
      moveList(.opened)
    } else if listPosition == .seeking {
      moveList(.placed(keepsStored: unread.savedEventId != nil))
    }
    return scrollMemory?.position(ofRoom: roomId)
  }

  func prepareUnread(remembered: TimelineScrollMemory.Position?) async {
    guard capturesReadPosition else { return }
    let position = await repository.readPosition()
    capturesReadPosition = false
    isLeft = false
    sentReceipts = false
    awaitsFirstUnread = false
    leftWhileSeeking = false
    unread = UnreadState(position: position, openedAt: now())
    forgetShownPlace()
    if case .message(let eventId, let offset) = remembered {
      unread.savedEventId = eventId
      unread.savedOffset = offset
    }
    let isRestoring = unread.savedEventId != nil
    let isBehind = position?.isAllRead == false
    guard pendingEventId == nil, isUnplaced, isRestoring || isBehind else { return }
    if case .loaded = state {
      isTimelineShown = false
      state = .loading
    }
    if !isRestoring { holdForUnread() }
  }

  func listAppeared() {
    listsOnScreen += 1
  }

  func listDisappeared() {
    listsOnScreen -= 1
    forgetPlaceOfLeftList()
  }

  func forgetPlaceOfLeftList() {
    guard isLeft, listsOnScreen == 0 else { return }
    chatWasCovered()
    moveList(.opened)
  }

  var shownPlaceRow: String? {
    guard case .message(let eventId, _) = shownPlace else { return nil }
    return rowId(containingEvent: eventId)
  }

  func forgetShownPlace() {
    shownPlace = nil
    lostPlaceSeeks = 0
  }

  func seekLostPlace(in list: [TimelineItem]) {
    guard case .message(let eventId, let offset) = shownPlace, shownPlaceRow == nil,
      !Self.holds(list, eventId), lostPlaceSeeks < Self.maxLostPlaceSeeks,
      listPosition.after(.lostPlace) == .seeking
    else { return }
    unread.savedEventId = eventId
    unread.savedOffset = offset
    lostPlaceSeeks += 1
    unreadPaging?.cancel()
    unreadPaging = nil
    moveList(.lostPlace)
  }

  var isUnplaced: Bool {
    if case .unplaced = listPosition { true } else { false }
  }

  var isHoldingForUnread: Bool { unreadDeadline != nil }

  var restoreTarget: String? { targetRow(.restore) }
  var restoreOffset: Double { listPosition.target?.offset ?? 0 }
  var unreadTarget: String? { targetRow(.unread) }
  var scrollTarget: String? { targetRow(.jump) }

  private func targetRow(_ kind: ListTarget.Kind) -> String? {
    listPosition.target.flatMap { $0.kind == kind ? $0.rowId : nil }
  }

  func moveList(_ event: ListEvent) {
    let wasSeeking = listPosition == .seeking
    let next = listPosition.after(event)
    if next != listPosition { listPosition = next }
    if wasSeeking, event == .dragged { holdsRowsUntilRest = true }
    guard wasSeeking, next != .seeking else { return }
    seekDeadline?.cancel()
    seekDeadline = nil
    unreadPaging?.cancel()
    scheduleMarkRead()
  }

  func go(
    to rowId: String, _ kind: ListTarget.Kind, offset: Double = 0, keepsStored: Bool = false
  ) {
    targetCount += 1
    moveList(
      .target(
        ListTarget(
          id: targetCount, kind: kind, rowId: rowId, offset: offset, keepsStored: keepsStored)))
  }

  private func holdForUnread() {
    guard unread.position?.isOffline != true else { return }
    if isUnplaced { listPosition = .unplaced(mayWait: true) }
    awaitsFirstUnread = true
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
    if holdsRowsUntilRest, listPosition == .reader {
      rowsHeldUntilRest = list
      return
    }
    rowsHeldUntilRest = nil
    noteStart(in: list)
    holdForSavedPlace(in: list)
    guard isHoldingForUnread else {
      show(list)
      if listPosition == .seeking, !list.isEmpty { startPaging() }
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

  func listCameToRest() {
    holdsRowsUntilRest = false
    guard let list = rowsHeldUntilRest else { return }
    rowsHeldUntilRest = nil
    receive(list)
  }

  private func startPaging() {
    guard unreadPaging == nil else { return }
    unreadPaging = Task { [weak self] in await self?.pageToUnread() }
  }

  private func holdForSavedPlace(in list: [TimelineItem]) {
    guard unread.savedEventId != nil, !isHoldingForUnread, isUnplaced,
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

  func releaseUnreadHold(searchesOn: Bool = true) {
    guard isHoldingForUnread else { return }
    let held = heldItems
    endHold()
    let isVoiceOver = isVoiceOverRunning()
    if searchesOn, !hasTimedOut, !isVoiceOver, held.map({ reachesPlace($0) }) != true {
      moveList(.seek)
    }
    if listPosition != .seeking { unreadPaging?.cancel() }
    if let held { show(held) }
    if isVoiceOver || unread.savedEventId == nil || held?.isEmpty == false, isUnplaced {
      moveList(.placed(keepsStored: unread.savedEventId != nil))
    }
    if isVoiceOver { releaseUnseenHold() }
  }

  private var hasTimedOut: Bool {
    guard let saved = unread.savedEventId else { return false }
    return scrollMemory?.hasTimedOut(saved, ofRoom: roomId) == true
  }

  var holdsReceiptsForUnseenUnread: Bool {
    awaitsFirstUnread && unread.position?.isAllRead == false
      && (unread.count > 0 || unread.isBeyondLoaded || leftWhileSeeking)
  }

  func firstUnreadShown() {
    guard awaitsFirstUnread else { return }
    awaitsFirstUnread = false
    scheduleMarkRead()
  }

  func showNewest() {
    readerChose()
    readerWentToNewest()
  }

  func readerWentToNewest() {
    releaseUnseenHold()
    reachedLatest()
  }

  private func releaseUnseenHold() {
    guard awaitsFirstUnread, !isUnplaced, listPosition != .seeking else { return }
    awaitsFirstUnread = false
    scheduleMarkRead()
  }

  func chatWasCovered() {
    if listPosition == .seeking { leftWhileSeeking = true }
    readerEngaged()
  }

  private func endHold() {
    heldItems = nil
    unreadDeadline?.cancel()
    unreadDeadline = nil
  }

  func stopUnreadHold() {
    holdsRowsUntilRest = false
    rowsHeldUntilRest = nil
    endHold()
    unreadPaging?.cancel()
    unreadPaging = nil
    seekDeadline?.cancel()
    seekDeadline = nil
  }

  func seekPlace(in list: [TimelineItem]) {
    guard listPosition == .seeking, !list.isEmpty else { return }
    if let saved = unread.savedEventId {
      if let row = rowId(containingEvent: saved) {
        scrollMemory?.clearTimedOut(ofRoom: roomId)
        shownPlace = .message(eventId: saved, offset: unread.savedOffset)
        go(to: row, .restore, offset: unread.savedOffset)
        holdReadReceiptForNewMessages()
        return
      }
      if reachedStart, lostPlaceSeeks == 0 {
        forgetStoredPlace()
        if !goToNewMessages() { moveList(.placed(keepsStored: false)) }
        return
      }
    } else if rows.contains(where: { $0.id == Self.unreadDividerId }) {
      go(to: Self.unreadDividerId, .unread)
      return
    } else if reachesPlace(list) {
      moveList(.placed(keepsStored: false))
      return
    }
    guard seekDeadline == nil else { return }
    seekDeadline = Task { [weak self] in
      guard let self else { return }
      await waitForSeekLimit(seekLimit)
      guard !Task.isCancelled else { return }
      giveUpPlaceSeek()
    }
  }

  private func giveUpPlaceSeek() {
    guard listPosition == .seeking else { return }
    guard let saved = unread.savedEventId else { return moveList(.placed(keepsStored: false)) }
    if lostPlaceSeeks == 0 { scrollMemory?.noteTimedOut(saved, ofRoom: roomId) }
    if !goToNewMessages() { moveList(.placed(keepsStored: true)) }
  }

  private func goToNewMessages() -> Bool {
    guard rows.contains(where: { $0.id == Self.unreadDividerId }) else { return false }
    go(to: Self.unreadDividerId, .unread, keepsStored: unread.savedEventId != nil)
    return true
  }

  func forgetStoredPlace() {
    scrollMemory?.remember(.bottom, ofRoom: roomId)
    unread.savedEventId = nil
    shownPlace = nil
  }

  func readerChose() {
    moveList(.newestChosen)
  }

  func readerEngaged() {
    moveList(
      .engaged(hasSavedPlace: unread.savedEventId != nil, isAtBottom: isListAtBottom))
  }

  private func pageToUnread() async {
    let limit =
      unread.savedEventId == nil ? Self.maxPagesToFirstUnread : Self.maxPagesToSavedPlace
    var pages = 0
    while pages < limit, isHoldingForUnread || listPosition == .seeking, !reachedStart,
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
    releaseUnreadHold(searchesOn: unread.savedEventId == nil)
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
    moveList(.missed(hasSavedPlace: unread.savedEventId != nil))
  }

  func restoreSettled(isAtBottom: Bool) {
    moveList(.arrived(atBottom: isAtBottom))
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
    go(to: Self.unreadDividerId, .unread)
    return true
  }

  func readerMoved() {
    unreadVisit += 1
    forgetShownPlace()
    moveList(.dragged)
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
      go(to: Self.unreadDividerId, .unread)
    } else {
      showToast(localized("Could not find that message"))
    }
  }
}
