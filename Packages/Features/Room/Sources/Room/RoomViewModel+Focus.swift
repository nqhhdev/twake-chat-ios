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
  static let focusWait: Duration = .seconds(5)

  public var isFocused: Bool { place != nil }

  public func returnToLive() async {
    jumpSequence += 1
    await leaveFocus()?.close()
  }

  func returnToLiveForSend() {
    jumpSequence += 1
    guard let left = leaveFocus() else { return }
    Task { await left.close() }
  }

  public func loadNewer() async {
    guard let current = place, !current.reachedEnd, !isLoadingNewer else { return }
    isLoadingNewer = true
    let epoch = timelineEpoch
    let reachedEnd = try? await current.timeline.loadNewer()
    guard epoch == timelineEpoch else { return }
    isLoadingNewer = false
    if reachedEnd == true { place?.reachedEnd = true }
  }

  public func readerSettledAtBottom() async {
    if place?.reachedEnd == true { await returnToLive() }
  }

  func showPlace(around eventId: String, jump: Int) async -> Bool {
    guard threadRootId == nil,
      let timeline = try? await repository.focusedTimeline(on: eventId)
    else { return false }
    guard jump == jumpSequence, let list = await firstList(of: timeline, holding: eventId),
      jump == jumpSequence, !isTimelineClosed
    else {
      await timeline.close()
      return false
    }
    enter(FocusedPlace(timeline: timeline, eventId: eventId), showing: list)
    return true
  }

  func reopenPlace() async {
    guard let current = place else { return }
    let timeline = try? await repository.focusedTimeline(on: current.eventId)
    var list: [TimelineItem]?
    if let timeline { list = await firstList(of: timeline, holding: current.eventId) }
    guard !isTimelineClosed, place?.timeline === current.timeline else {
      await timeline?.close()
      return
    }
    guard let timeline, let list else {
      await timeline?.close()
      await returnToLive()
      return
    }
    place = FocusedPlace(timeline: timeline, eventId: current.eventId)
    follow(timeline, from: list)
  }

  func dropFocus() {
    jumpSequence += 1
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
    show(items)
    isFollowingLive = true
    return left.timeline
  }

  private func switchTimeline() {
    timelineEpoch += 1
    isLoadingOlder = false
    isLoadingNewer = false
    topArmed = true
    highlightedEventId = nil
    scrollTarget = nil
    endSelecting()
  }
}
