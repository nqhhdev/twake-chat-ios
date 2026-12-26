import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

/// A server search that answers from a list of pages and records what it was asked.
private final class FakeRoomSearch: RoomSearchRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _pages: [String?: RoomSearchPage] = [:]
  private var _asked: [String] = []

  func answer(_ page: RoomSearchPage, from nextBatch: String? = nil) {
    lock.withLock { _pages[nextBatch] = page }
  }

  var asked: [String] { lock.withLock { _asked } }

  private var _onDevice: [RoomSearchResult] = []
  private var _askedOnDevice: [String] = []

  var onDevice: [RoomSearchResult] {
    get { lock.withLock { _onDevice } }
    set { lock.withLock { _onDevice = newValue } }
  }
  var askedOnDevice: [String] { lock.withLock { _askedOnDevice } }

  func searchOnDevice(_ term: String, roomId: String) async -> [RoomSearchResult] {
    lock.withLock {
      _askedOnDevice.append("\(term)@\(roomId)")
      return _onDevice
    }
  }

  func search(_ term: String, roomId: String, from nextBatch: String?)
    async throws(RoomSearchError) -> RoomSearchPage
  {
    let page = lock.withLock {
      _asked.append("\(term)@\(nextBatch ?? "start")")
      return _pages[nextBatch]
    }
    guard let page else { throw .requestFailed }
    return page
  }
}

@MainActor
struct RoomSearchViewModelTests {
  private func result(_ id: String) -> RoomSearchResult {
    RoomSearchResult(
      eventId: id, senderId: "@bob:example.org", senderName: "Bob", date: .now, text: "lunch")
  }

  private func item(_ id: String, _ text: String) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: "$\(id)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: .now, body: .text(text))))
  }

  @Test func aResultRowKeepsASpoilerHiddenAndIsStillFoundByIt() async {
    var secret = AttributedString("butler")
    secret[SpoilerAttribute.self] = true
    let spoiled = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("it is the butler"), formatted: AttributedString("it is the ") + secret)
    let timeline = FakeTimelineRepository()
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: nil, textTimeline: timeline, isEncrypted: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { timeline.calls.contains(.open) }
    timeline.publish([TimelineItem(id: "1", kind: .message(spoiled))])
    await waitUntil { viewModel.mode == .onDevice }
    viewModel.query = "butler"
    await waitUntil { !viewModel.results.isEmpty }
    #expect(viewModel.results.map(\.text) == ["it is the Spoiler"])
    timeline.finish()
    await task.value
  }

  @Test func aChatThatIsNotEncryptedAsksTheServerAndPages() async {
    let server = FakeRoomSearch()
    server.answer(RoomSearchPage(results: [result("$1")], nextBatch: "b2"))
    server.answer(RoomSearchPage(results: [result("$2")], nextBatch: nil), from: "b2")
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: server, textTimeline: FakeTimelineRepository(),
      isEncrypted: { false })
    await viewModel.start()
    #expect(viewModel.mode == .server)
    viewModel.query = "lunch"
    await waitUntil { !viewModel.results.isEmpty }
    #expect(viewModel.results.map(\.eventId) == ["$1"])
    #expect(viewModel.hasMore)
    await viewModel.loadMore()
    #expect(viewModel.results.map(\.eventId) == ["$1", "$2"])
    #expect(viewModel.hasMore == false)
    #expect(server.asked == ["lunch@start", "lunch@b2"])
  }

  @Test func typingQuicklyAsksTheServerOnceForTheLastText() async throws {
    let server = FakeRoomSearch()
    server.answer(RoomSearchPage(results: [result("$1")], nextBatch: nil))
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: server, textTimeline: nil, isEncrypted: { false })
    await viewModel.start()
    viewModel.query = "l"
    viewModel.query = "lu"
    viewModel.query = "lunch"
    await waitUntil { !viewModel.results.isEmpty }
    #expect(server.asked == ["lunch@start"])
  }

  @Test func theServerTermLeavesOutLinkSchemes() {
    #expect(RoomSearchViewModel.serverTerm("see https://twake.app") == "see twake.app")
    #expect(RoomSearchViewModel.serverTerm("  lunch ") == "lunch")
  }

  @Test func anEncryptedChatIsSearchedOnTheDeviceIgnoringCaseAndAccents() async {
    let timeline = FakeTimelineRepository()
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: FakeRoomSearch(), textTimeline: timeline, isEncrypted: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { timeline.calls.contains(.open) }
    timeline.publish([
      item("1", "Déjeuner à midi"), item("2", "see you"), item("3", "dejeuner demain"),
    ])
    await waitUntil { viewModel.mode == .onDevice }
    viewModel.query = "d"
    #expect(viewModel.results.isEmpty)
    viewModel.query = "DEJEUNER"
    await waitUntil { viewModel.results.count >= 2 }
    #expect(viewModel.results.map(\.eventId) == ["$3", "$1"])
    viewModel.query = "dejeuner midi"
    #expect(viewModel.results.map(\.eventId) == ["$1"])
    timeline.finish()
    await task.value
  }

  @Test func anEncryptedChatAlsoShowsOlderMessagesFromTheDeviceIndex() async {
    let timeline = FakeTimelineRepository()
    let server = FakeRoomSearch()
    let old = RoomSearchResult(
      eventId: "$9", senderId: "@ann:example.org", senderName: "Ann",
      date: Date(timeIntervalSince1970: 1), text: "Lunch last year", roomId: "!r")
    let loadedAgain = RoomSearchResult(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob",
      date: Date(timeIntervalSince1970: 2), text: "lunch at noon", roomId: "!r")
    let stale = RoomSearchResult(
      eventId: "$8", senderId: "@ann:example.org", senderName: "Ann",
      date: Date(timeIntervalSince1970: 3), text: "dinner", roomId: "!r")
    server.onDevice = [loadedAgain, stale, old]
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: server, textTimeline: timeline, isEncrypted: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { timeline.calls.contains(.open) }
    timeline.publish([item("1", "lunch at noon"), item("2", "see you")])
    await waitUntil { viewModel.mode == .onDevice }
    viewModel.query = "lunch"
    await waitUntil { viewModel.results.count >= 2 }
    #expect(viewModel.results.map(\.eventId) == ["$1", "$9"])
    #expect(viewModel.results.last?.roomId == nil)
    #expect(server.askedOnDevice == ["lunch@!r"])
    #expect(server.asked.isEmpty)
    timeline.finish()
    await task.value
  }

  @Test func onTheDeviceOlderMessagesLoadUntilTheStart() async {
    let timeline = FakeTimelineRepository()
    timeline.reachesStart = true
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: nil, textTimeline: timeline, isEncrypted: { true })
    let task = Task { await viewModel.start() }
    await waitUntil { timeline.calls.contains(.open) }
    await waitUntil { viewModel.mode == .onDevice }
    viewModel.query = "lunch"
    #expect(viewModel.hasMore)
    await waitUntil {
      if !timeline.calls.contains(.loadOlder) { await viewModel.loadOlderWhileVisible() }
      return timeline.calls.contains(.loadOlder)
    }
    #expect(viewModel.reachedStart)
    #expect(viewModel.hasMore == false)
    timeline.finish()
    await task.value
  }

  @Test func theOlderMessagesRowOnScreenGetsPageAfterPage() async {
    let timeline = FakeTimelineRepository()
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: nil, textTimeline: timeline, isEncrypted: { true })
    viewModel.pagePause = .zero
    let task = Task { await viewModel.start() }
    await waitUntil { viewModel.mode == .onDevice && timeline.calls.contains(.open) }
    viewModel.query = "lunch"
    timeline.beforeOlderAnswers = { [weak timeline] in
      guard let timeline else { return }
      timeline.reachesStart = timeline.calls.filter { $0 == .loadOlder }.count >= 3
    }
    let row = Task { await viewModel.loadOlderWhileVisible() }
    await waitUntil { viewModel.reachedStart }
    row.cancel()
    await row.value
    #expect(viewModel.reachedStart)
    #expect(timeline.calls.filter { $0 == .loadOlder }.count == 3)
    timeline.finish()
    await task.value
  }

  @Test func aSearchWithoutHitsStopsAtALimitAndTheButtonGoesOn() async {
    let timeline = FakeTimelineRepository()
    let viewModel = RoomSearchViewModel(
      roomId: "!r", server: nil, textTimeline: timeline, isEncrypted: { true })
    viewModel.pagePause = .zero
    let task = Task { await viewModel.start() }
    await waitUntil { viewModel.mode == .onDevice && timeline.calls.contains(.open) }
    viewModel.query = "lunch"
    await waitUntil {
      await viewModel.loadOlderWhileVisible()
      return viewModel.isPaused
    }
    let pages = timeline.calls.filter { $0 == .loadOlder }.count
    #expect(pages == HistoryLoading.maxUnshownPages)

    viewModel.resumeLoadingOlder()
    await viewModel.loadOlderWhileVisible()
    #expect(timeline.calls.filter { $0 == .loadOlder }.count == 2 * pages)
    viewModel.query = "dinner"
    #expect(!viewModel.isPaused)
    timeline.finish()
    await task.value
  }
}
