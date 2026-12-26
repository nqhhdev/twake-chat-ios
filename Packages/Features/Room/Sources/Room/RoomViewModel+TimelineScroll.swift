import Domain
import Foundation
import SwiftUI

/// Paging older history and jumping to a message or a day in the timeline.
extension RoomViewModel {
  /// Loads one older page. Returns `false` only when the page failed; a call while a page is loading, or at the start
  /// of the room, does nothing and returns `true`.
  @discardableResult
  public func loadOlder() async -> Bool {
    guard !isLoadingOlder, !reachedStart else { return true }
    holdReadingPlace()
    isLoadingOlder = true
    let epoch = timelineEpoch
    defer { if epoch == timelineEpoch { isLoadingOlder = false } }
    do {
      let reachesStart =
        if let place {
          try await place.timeline.loadOlder()
        } else {
          try await repository.loadOlder()
        }
      if epoch == timelineEpoch, place != nil || threadRootId != nil {
        reachedStart = reachesStart
      }
      return true
    } catch {
      // Scrolling up again tries once more.
      return false
    }
  }

  public func loadOlderAtTop() async {
    var emptyPages = 0
    while !reachedStart, !isHistoryPaused, !Task.isCancelled,
      emptyPages < historyLoading.maxEmptyPagesAtTop
    {
      if !isLoadingOlder {
        let generation = rowsGeneration
        let count = rows.count
        let first = rows.first?.id
        guard await loadOlder() else { return }
        if rowsGeneration == generation, !reachedStart {
          await waitForRows(after: generation, upTo: historyLoading.pause * 4)
        }
        emptyPages = rows.count == count && rows.first?.id == first ? emptyPages + 1 : 0
      }
      try? await Task.sleep(for: historyLoading.pause)
    }
  }

  public func loadNewerAtBottom() async {
    while !Task.isCancelled, let current = place, !current.reachedEnd {
      if !isLoadingNewer {
        let newest = rows.last?.id
        await loadNewer()
        guard rows.last?.id != newest else { return }
      }
      try? await Task.sleep(for: historyLoading.pause)
    }
  }

  func holdReadingPlace() {
    guard let visibleRows, visibleRows.isNearTop else { return }
    visibleRows.pageAnchor = paginationAnchor(
      frames: visibleRows.shownFrames, viewport: visibleRows.viewport)
  }

  func paginationAnchor(frames: [String: CGRect], viewport: CGRect) -> PaginationAnchor? {
    let rows = rows
    let top =
      rows.firstIndex { row in
        guard let frame = frames[row.id] else { return false }
        return frame.maxY > viewport.minY && frame.minY < viewport.maxY
      } ?? rows.startIndex
    let candidates = rows[top...].filter { !$0.isDayDivider }.prefix(2)
    guard var row = candidates.first else { return nil }
    if let next = candidates.dropFirst().first, let frame = frames[next.id],
      frame.minY < viewport.maxY
    {
      row = next
    }
    guard let frame = frames[row.id] else {
      return PaginationAnchor(rowId: row.id, point: RoomMetrics.topAnchor)
    }
    let point = PaginationAnchor.point(
      offset: frame.minY - viewport.minY, rowHeight: frame.height, viewportHeight: viewport.height)
    return PaginationAnchor(rowId: row.id, point: point)
  }

  private func waitForRunningPage() async {
    while isLoadingOlder, !Task.isCancelled {
      try? await Task.sleep(for: historyLoading.pause)
    }
  }

  public func loadOlderWhileVisible() async {
    var pages = 0
    var failures = 0
    while !reachedStart, !Task.isCancelled {
      guard pages < historyLoading.maxAutomaticPages, failures < historyLoading.maxFailures else {
        isHistoryPaused = true
        return
      }
      if isLoadingOlder {
        // A page is on its way (the one asked when the chat opened, or a jump): wait for it. Counting it as a page
        // paused a slow room after a few seconds with nothing loaded.
        try? await Task.sleep(for: historyLoading.pause)
        continue
      }
      if await loadOlder() {
        pages += 1
        failures = 0
      } else {
        failures += 1
      }
      try? await Task.sleep(
        for: failures == 0 ? historyLoading.pause : historyLoading.pauseAfterFailure)
    }
  }

  /// What the timeline shows in place of messages while it has none, so the screen is never blank.
  public enum Placeholder: Equatable, Sendable {
    /// Older pages are loading.
    case loading
    /// Loading stopped by itself; the user asks for more.
    case paused
  }

  /// `nil` once a message shows or the start of the room is reached (the empty-chat card takes over there).
  public var placeholder: Placeholder? {
    guard case .loaded = state, !reachedStart else { return nil }
    if rows.contains(where: \.isMessage) { return nil }
    return isHistoryPaused ? .paused : .loading
  }

  var offersEarlierMessages: Bool {
    !isLoadingOlder && (isHistoryPaused || !readerTouched)
  }

  public func resumeHistory() async {
    isHistoryPaused = false
    readerTouched = true
    await loadOlder()
  }

  /// Keeps `reachedStart` true to the list on screen. The SDK empties and refills a timeline after a gap in sync; the
  /// refilled list no longer holds the start of the room, and without this the room stayed empty with nothing asking
  /// for older messages.
  func noteStart(in list: [TimelineItem]) {
    if list.contains(where: { $0.kind == .timelineStart }) {
      reachedStart = true
      sawTimelineStart = true
    } else if sawTimelineStart {
      sawTimelineStart = false
      reachedStart = false
      isHistoryPaused = false
    }
  }

  /// The timeline item id of the message `eventId`, or `nil` when it is not loaded.
  func itemId(ofEvent eventId: String) -> String? {
    guard case .loaded(let items) = state else { return nil }
    return items.first {
      if case .message(let message) = $0.kind { message.eventId == eventId } else { false }
    }?.id
  }

  public static let maxPagesToFind = 10

  public func jump(toEvent eventId: String, maxPages: Int = maxPagesToFind) async {
    if isLeft || isTimelineClosed {
      pendingEventId = eventId
      return
    }
    didRestoreScroll = true
    releaseUnreadHold()
    jumpSequence += 1
    isOpeningPlace = false
    let jump = jumpSequence
    let opened = startCount
    if flash(eventId) { return }
    if place != nil, Self.holds(live.items, eventId) {
      let left = leaveFocus()
      flash(eventId)
      await left?.close()
      return
    }
    let outcome = await showPlace(around: eventId, jump: jump)
    if outcome == .shown {
      flash(eventId)
      return
    }
    guard jump == jumpSequence,
      !keepsInterruptedJump(to: eventId, maxPages: maxPages, opened: opened)
    else { return }
    await leaveFocus()?.close()
    guard jump == jumpSequence else { return }
    let limit = outcome == .failed ? Self.maxFallbackPages : maxPages
    await page(to: eventId, limit: limit, jump: jump, opened: opened)
  }

  private func page(to eventId: String, limit: Int, jump: Int, opened: Int) async {
    var pages = 0
    while rowId(containingEvent: eventId) == nil {
      guard !reachedStart, pages < limit else { break }
      if isLoadingOlder {
        await waitForRunningPage()
        guard jump == jumpSequence else { return }
        guard !isLoadingOlder else { break }
        continue
      }
      let generation = rowsGeneration
      let loaded = await loadOlder()
      guard jump == jumpSequence else { return }
      guard loaded else { break }
      pages += 1
      if rowId(containingEvent: eventId) != nil || reachedStart { break }
      if rowsGeneration == generation {
        await waitForRows(after: generation, upTo: .seconds(1))
        guard jump == jumpSequence else { return }
      }
    }
    if flash(eventId) { return }
    if keepsInterruptedJump(to: eventId, maxPages: limit, opened: opened) { return }
    showToast(localized("Could not find that message"))
  }

  @discardableResult
  func flash(_ eventId: String) -> Bool {
    guard let id = rowId(containingEvent: eventId) else { return false }
    scrollTarget = id
    highlightedEventId = eventId
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.6))
      if self?.highlightedEventId == eventId { self?.highlightedEventId = nil }
    }
    return true
  }

  /// Scrolls to the first message sent on `date`'s day or later, loading older pages until the timeline reaches that
  /// day (at most `maxPages`). Works in encrypted chats, since it reads the decrypted timeline.
  public func jump(toDate date: Date, calendar: Calendar = .current, maxPages: Int = 200) async {
    await returnToLive()
    let day = calendar.startOfDay(for: date)
    var pages = 0
    while !reachedStart, pages < maxPages, oldestMessageDate.map({ $0 >= day }) ?? true {
      if isLoadingOlder {
        await waitForRunningPage()
        guard !isLoadingOlder else { break }
        continue
      }
      let generation = rowsGeneration
      guard await loadOlder() else { break }
      pages += 1
      await waitForRows(after: generation, upTo: .milliseconds(120))
    }
    guard let target = firstMessage(onOrAfter: day), let eventId = target.eventId else {
      showToast(localized("No messages from that day"))
      return
    }
    await jump(toEvent: eventId)
  }

  /// Scrolls to the room's first message, loading older pages until the start of the room (web: "Jump to start").
  public func jumpToStart() async {
    await jump(toDate: .distantPast)
  }

  /// The date of the oldest loaded message.
  var oldestMessageDate: Date? {
    guard case .loaded(let items) = state else { return nil }
    return items.lazy.compactMap { item -> Date? in
      if case .message(let message) = item.kind { message.date } else { nil }
    }.first
  }

  /// The first loaded message sent at or after `day`.
  func firstMessage(onOrAfter day: Date) -> TimelineMessage? {
    guard case .loaded(let items) = state else { return nil }
    for item in items {
      if case .message(let message) = item.kind, message.date >= day, message.eventId != nil {
        return message
      }
    }
    return nil
  }

  /// Keeps where the chat is left: on the newest message, or the message at the top of the screen (the first one at
  /// or after `topRowId`, which may be a day divider). Nothing is kept for a thread.
  public func rememberScroll(isAtBottom: Bool, topRowId: String?) {
    guard let scrollMemory, place == nil, case .loaded = state else { return }
    let position: TimelineScrollMemory.Position =
      if !isAtBottom, let topRowId, let eventId = firstEventId(atOrAfterRow: topRowId) {
        .message(eventId: eventId)
      } else {
        .bottom
      }
    scrollMemory.remember(position, ofRoom: roomId)
  }

  /// When the first messages show, puts the message the chat was left on back at the top of the screen. A link to
  /// a message opens there instead, and a message no longer loaded leaves the chat on its newest message, as on the
  /// web.
  func restoreScroll(in list: [TimelineItem]) {
    guard !didRestoreScroll, !list.isEmpty else { return }
    didRestoreScroll = true
    guard pendingEventId == nil else { return }
    if let saved = unread.savedEventId, let row = rowId(containingEvent: saved) {
      restoreTarget = row
      holdReadReceiptForNewMessages()
    } else if unread.position?.isAllRead != true,
      rows.contains(where: { $0.id == Self.unreadDividerId })
    {
      restoreTarget = Self.unreadDividerId
    }
  }

  /// The event id of the first message shown in or after the row `rowId`.
  private func firstEventId(atOrAfterRow rowId: String) -> String? {
    let rows = rows
    guard let start = rows.firstIndex(where: { $0.id == rowId }) else { return nil }
    for row in rows[start...] {
      switch row {
      case .message(let model): if let eventId = model.message.eventId { return eventId }
      case .album(let model):
        if let eventId = model.messages.lazy.compactMap(\.eventId).first { return eventId }
      case .other, .notices: continue
      }
    }
    return nil
  }

  /// The row that shows `eventId`: its own, or the album it belongs to.
  private func rowId(containingEvent eventId: String) -> String? {
    for row in rows {
      switch row {
      case .message(let model) where model.message.eventId == eventId: return row.id
      case .album(let model) where model.messages.contains(where: { $0.eventId == eventId }):
        return row.id
      default: continue
      }
    }
    return nil
  }
}

struct PaginationAnchor: Equatable {
  let rowId: String
  let point: UnitPoint

  static func point(offset: CGFloat, rowHeight: CGFloat, viewportHeight: CGFloat) -> UnitPoint {
    let room = viewportHeight - rowHeight
    guard abs(room) > 1 else { return RoomMetrics.topAnchor }
    return UnitPoint(x: 0, y: offset / room)
  }
}

extension ChatRow {
  var isDayDivider: Bool {
    if case .other(let item) = self, case .dayDivider = item.kind { true } else { false }
  }

  var isMessage: Bool {
    switch self {
    case .message, .album: true
    case .other, .notices: false
    }
  }
}
