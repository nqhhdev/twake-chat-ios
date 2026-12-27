import Domain
import Foundation

struct FocusedPlace {
  var timeline: any FocusedTimeline
  let eventId: String
  var reachedEnd = false
}

struct LiveTimelineState {
  var items: [TimelineItem] = []
  var reachedStart = false
  var sawStart = false
  var isHistoryPaused = false
}

extension RoomViewModel {
  static let maxFallbackPages = 5
  static let maxEmptyForwardPages = 5
  static let focusWait: Duration = .seconds(5)

  public var isFocused: Bool { place != nil }

  var newestRingAt: Date? {
    var list = live.items
    if place == nil {
      guard case .loaded(let shown) = state else { return nil }
      list = shown
    }
    for item in list.reversed() {
      if case .call(let call) = item.kind { return call.date }
    }
    return nil
  }

  public func returnToLive() async {
    jumpSequence += 1
    isOpeningPlace = false
    await leaveFocus()?.close()
  }

  func returnToLiveForSend() {
    reachedLatest()
    jumpSequence += 1
    isOpeningPlace = false
    guard let left = leaveFocus() else { return }
    Task { await left.close() }
  }

  public func loadNewer() async {
    guard let current = place, !current.reachedEnd, !isLoadingNewer else { return }
    isLoadingNewer = true
    let epoch = timelineEpoch
    var pages = 0
    let newest = rows.last?.id
    while pages < Self.maxEmptyForwardPages, rows.last?.id == newest, !Task.isCancelled {
      let generation = rowsGeneration
      let reachedEnd = try? await current.timeline.loadNewer()
      guard epoch == timelineEpoch else { return }
      guard let reachedEnd else { break }
      if reachedEnd {
        place?.reachedEnd = true
        break
      }
      pages += 1
      await waitForRows(after: generation, upTo: .seconds(1))
      guard epoch == timelineEpoch else { return }
    }
    isLoadingNewer = false
  }

  public func readerSettledAtBottom() async {
    moveList(.restedAtBottom)
    if place?.reachedEnd == true { await returnToLive() }
    if place == nil { readerWentToNewest() }
  }

  enum PlaceOutcome {
    case shown, refused, failed
  }

  func showPlace(around eventId: String, jump: Int) async -> PlaceOutcome {
    guard threadRootId == nil else { return .refused }
    isOpeningPlace = true
    defer { if jump == jumpSequence { isOpeningPlace = false } }
    let timeline: (any FocusedTimeline)?
    do {
      timeline = try await repository.focusedTimeline(on: eventId)
    } catch {
      return .failed
    }
    guard let timeline else { return .refused }
    guard jump == jumpSequence, let list = await firstList(of: timeline, holding: eventId),
      jump == jumpSequence, !isTimelineClosed
    else {
      await timeline.close()
      return .failed
    }
    enter(FocusedPlace(timeline: timeline, eventId: eventId), showing: list)
    return .shown
  }

  func keepsInterruptedJump(to eventId: String, maxPages: Int, opened: Int) -> Bool {
    guard isTimelineClosed || opened != startCount else { return false }
    if isTimelineClosed {
      pendingEventId = eventId
    } else {
      Task { await jump(toEvent: eventId, maxPages: maxPages) }
    }
    return true
  }

  func reopenPlace() async {
    guard let current = place else { return }
    let jump = jumpSequence
    let timeline = try? await repository.focusedTimeline(on: current.eventId)
    var list: [TimelineItem]?
    if let timeline { list = await firstList(of: timeline, holding: current.eventId) }
    guard !isTimelineClosed, place?.timeline === current.timeline else {
      await timeline?.close()
      return
    }
    guard let timeline, let list else {
      let left = leaveFocus()
      await left?.close()
      await timeline?.close()
      return
    }
    place = FocusedPlace(timeline: timeline, eventId: current.eventId)
    follow(timeline, from: list)
    if jump == jumpSequence { flash(current.eventId) }
  }

  func hideFocusedRows() {
    guard place != nil else { return }
    placeFeed?.cancel()
    state = .loading
  }

  func dropFocus() {
    jumpSequence += 1
    isOpeningPlace = false
    guard let left = place else { return }
    placeFeed?.cancel()
    placeFeed = nil
    place = nil
    switchTimeline()
    live = LiveTimelineState()
    isTimelineShown = false
    state = .loading
    Task { await left.timeline.close() }
  }

  func noteLive(_ list: [TimelineItem]) {
    live.items = list
    if list.contains(where: { $0.kind == .timelineStart }) {
      live.reachedStart = true
      live.sawStart = true
    } else if live.sawStart {
      live.sawStart = false
      live.reachedStart = false
      live.isHistoryPaused = false
    }
  }

  nonisolated static func holds(_ items: [TimelineItem], _ eventId: String) -> Bool {
    items.contains {
      if case .message(let message) = $0.kind { message.eventId == eventId } else { false }
    }
  }

  private func firstList(
    of timeline: any FocusedTimeline, holding eventId: String
  ) async -> [TimelineItem]? {
    let items = timeline.items
    return try? await withTimeout(Self.focusWait, clock: rowsClock) {
      for await list in items where Self.holds(list, eventId) { return list }
      throw TimelineError.unavailable
    }
  }

  private func enter(_ next: FocusedPlace, showing list: [TimelineItem]) {
    let previous = place
    if previous == nil {
      var shown: [TimelineItem] = []
      if case .loaded(let items) = state { shown = items }
      live = LiveTimelineState(
        items: shown, reachedStart: reachedStart, sawStart: sawTimelineStart,
        isHistoryPaused: isHistoryPaused)
    }
    cancelMarkRead()
    place = next
    switchTimeline()
    reachedStart = false
    sawTimelineStart = false
    isHistoryPaused = false
    follow(next.timeline, from: list)
    if let previous { Task { await previous.timeline.close() } }
  }

  private func follow(_ timeline: any FocusedTimeline, from list: [TimelineItem]) {
    placeFeed?.cancel()
    showFocused(list)
    let items = timeline.items
    placeFeed = Task { [weak self] in
      for await list in items where !Task.isCancelled { self?.showFocused(list) }
    }
  }

  private func showFocused(_ list: [TimelineItem]) {
    noteStart(in: list)
    forgetGonePictures(in: list)
    forgetRedactedEntries(in: list)
    forgetOutdatedTranslations(in: list)
    state = .loaded(list)
  }

  func leaveFocus() -> (any FocusedTimeline)? {
    guard let left = place else { return nil }
    placeFeed?.cancel()
    placeFeed = nil
    place = nil
    switchTimeline()
    reachedStart = live.reachedStart
    sawTimelineStart = live.sawStart
    isHistoryPaused = live.isHistoryPaused
    let items = live.items
    live = LiveTimelineState()
    forgetRedactedEntries(in: items)
    forgetOutdatedTranslations(in: items)
    show(items)
    isFollowingLive = true
    return left.timeline
  }

  private func switchTimeline() {
    timelineEpoch += 1
    isLoadingOlder = false
    isLoadingNewer = false
    readerTouched = false
    highlightedEventId = nil
    if listPosition.target != nil { moveList(.newestChosen) }
    endSelecting()
  }
}
