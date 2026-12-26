import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomContentViewModelTests {
  private let media = MediaReference(source: "mxc://example.org/a")

  private func item(
    _ id: String, _ body: TimelineMessage.Body, media: MediaReference? = nil,
    date: Date = Date(timeIntervalSince1970: 1_790_000_000)
  ) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: "$\(id)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: date, body: body, media: media)))
  }

  @Test func theMediaTabKeepsPicturesAndVideosNewestFirst() {
    let items = [
      item("1", .image(caption: nil), media: media),
      item("2", .text("hello")),
      item("3", .video(caption: nil), media: media),
      item("4", .image(caption: nil)),
      item("5", .file(name: "a.pdf"), media: media),
    ]
    let entries = RoomContentViewModel.entries(in: items, kind: .media)
    #expect(entries.map(\.id) == ["3", "1"])
  }

  @Test func theFilesTabKeepsFilesOnly() {
    let items = [
      item("1", .file(name: "a.pdf"), media: media),
      item("2", .audio(caption: nil), media: media),
      item("3", .image(caption: nil), media: media),
    ]
    #expect(RoomContentViewModel.entries(in: items, kind: .files).map(\.id) == ["1"])
  }

  @Test func theLinksTabKeepsTheFirstWebLinkOfATextMessage() {
    let items = [
      item("1", .text("see https://twake.app/a and https://linagora.com")),
      item("2", .text("no link here")),
      item("3", .notice("mail me at bob@example.org")),
      item("4", .emote("likes http://example.org/b")),
    ]
    let entries = RoomContentViewModel.entries(in: items, kind: .links)
    #expect(entries.map(\.id) == ["4", "1"])
    #expect(entries.map(\.link?.absoluteString) == ["http://example.org/b", "https://twake.app/a"])
  }

  @Test func aLinkHiddenInASpoilerIsNotListed() {
    var secret = AttributedString("https://example.org/secret")
    secret[SpoilerAttribute.self] = true
    let hidden = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("https://example.org/secret"), formatted: secret)
    let items = [TimelineItem(id: "1", kind: .message(hidden))]
    #expect(RoomContentViewModel.entries(in: items, kind: .links).isEmpty)
  }

  @Test func aLabelledLinkOutsideASpoilerIsListedAndPreviewed() {
    let message = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("[docs](https://example.org/docs) ||s||"),
      formatted: MatrixHTML.attributedString(
        from: #"<a href="https://example.org/docs">docs</a> <span data-mx-spoiler>s</span>"#))
    let items = [TimelineItem(id: "1", kind: .message(message))]
    let entries = RoomContentViewModel.entries(in: items, kind: .links)
    #expect(entries.map(\.link?.absoluteString) == ["https://example.org/docs"])
    #expect(RoomViewModel.previewLink(of: message)?.absoluteString == "https://example.org/docs")
  }

  @Test func aMentionBeforeAnAddressIsNotTheLinkOfASpoilerMessage() {
    let message = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("Ann https://example.org/a ||s||"),
      formatted: MatrixHTML.attributedString(
        from: #"<a href="https://matrix.to/#/@ann:example.org">Ann</a> "#
          + #"https://example.org/a <span data-mx-spoiler>s</span>"#))
    let items = [TimelineItem(id: "1", kind: .message(message))]
    let entries = RoomContentViewModel.entries(in: items, kind: .links)
    #expect(entries.map(\.link?.absoluteString) == ["https://example.org/a"])
    #expect(RoomViewModel.previewLink(of: message)?.absoluteString == "https://example.org/a")
  }

  @Test func entriesAreGroupedByMonth() async {
    let repository = FakeTimelineRepository()
    let viewModel = RoomContentViewModel(
      kind: .media, repository: repository, media: FakeMediaRepository())
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    let october = Date(timeIntervalSince1970: 1_791_000_000)
    let november = Date(timeIntervalSince1970: 1_794_000_000)
    repository.publish([
      item("1", .image(caption: nil), media: media, date: october),
      item("2", .image(caption: nil), media: media, date: november),
      item("3", .video(caption: nil), media: media, date: november),
    ])
    await waitUntil { viewModel.entries.count >= 3 }
    #expect(viewModel.months.map { $0.entries.map(\.id) } == [["3", "2"], ["1"]])
    #expect(viewModel.pictures.map(\.id) == ["2", "1"])
    repository.finish()
    await task.value
  }

  @Test func loadingOlderPagesStopsAtTheStartOfTheRoom() async {
    let repository = FakeTimelineRepository()
    repository.reachesStart = true
    let viewModel = RoomContentViewModel(
      kind: .files, repository: repository, media: FakeMediaRepository())
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    await waitUntil {
      if !viewModel.reachedStart { await viewModel.loadOlder() }
      return viewModel.reachedStart
    }
    await viewModel.loadOlderWhileVisible()
    #expect(repository.calls.filter { $0 == .loadOlder }.count == 1)
    repository.finish()
    await task.value
  }

  @Test(arguments: [RoomContentKind.media, .files, .links])
  func aSecondPageIsRequestedAndMerged(kind: RoomContentKind) async {
    let repository = FakeTimelineRepository()
    let viewModel = RoomContentViewModel(
      kind: kind, repository: repository, media: FakeMediaRepository())
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    let older = Date(timeIntervalSince1970: 1_700_000_000)
    let newer = Date(timeIntervalSince1970: 1_790_000_000)
    repository.publish([page(kind, "first", date: newer)])
    await waitUntil { viewModel.entries.map(\.id) == ["first"] }
    await waitUntil { repository.calls.contains(.loadOlder) }
    repository.publish([
      page(kind, "second", date: older),
      page(kind, "first", date: newer),
    ])
    await waitUntil { viewModel.entries.map(\.id) == ["first", "second"] }
    #expect(repository.calls.filter { $0 == .loadOlder }.count == 1)
    #expect(!viewModel.reachedStart)
    repository.finish()
    await task.value
  }

  private func page(_ kind: RoomContentKind, _ id: String, date: Date) -> TimelineItem {
    let body: TimelineMessage.Body =
      switch kind {
      case .media: .image(caption: nil)
      case .files: .file(name: "\(id).pdf")
      case .links, .text: .text("see https://example.org/\(id)")
      }
    return item(id, body, media: kind == .links || kind == .text ? nil : media, date: date)
  }

  @Test func theLoaderOnScreenKeepsPagingUntilItGoes() async {
    let repository = FakeTimelineRepository()
    let viewModel = RoomContentViewModel(
      kind: .files, repository: repository, media: FakeMediaRepository())
    viewModel.pagePause = .zero
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish([])
    let loader = Task { await viewModel.loadOlderWhileVisible() }
    await waitUntil { repository.calls.filter { $0 == .loadOlder }.count >= 4 }
    loader.cancel()
    await loader.value
    let pages = repository.calls.filter { $0 == .loadOlder }.count
    await Task.yield()
    #expect(repository.calls.filter { $0 == .loadOlder }.count == pages)
    repository.finish()
    await task.value
  }

  @Test func aListTheSDKEmptiedIsNoLongerAtTheStart() async {
    let repository = FakeTimelineRepository()
    let viewModel = RoomContentViewModel(
      kind: .files, repository: repository, media: FakeMediaRepository())
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish([
      TimelineItem(id: "start", kind: .timelineStart),
      page(.files, "first", date: Date(timeIntervalSince1970: 1_700_000_000)),
    ])
    await waitUntil { viewModel.reachedStart }
    repository.publish([])
    await waitUntil { !viewModel.reachedStart }
    #expect(!viewModel.reachedStart)
    repository.finish()
    await task.value
  }

  @Test func pagesThatShowNothingStopAtALimitAndTheButtonGoesOn() async {
    let repository = FakeTimelineRepository()
    let viewModel = RoomContentViewModel(
      kind: .files, repository: repository, media: FakeMediaRepository())
    viewModel.pagePause = .zero
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    repository.publish([])
    await waitUntil {
      await viewModel.loadOlderWhileVisible()
      return viewModel.isPaused
    }
    let pages = repository.calls.filter { $0 == .loadOlder }.count
    #expect(pages == HistoryLoading.maxUnshownPages)

    await viewModel.loadOlderWhileVisible()
    #expect(repository.calls.filter { $0 == .loadOlder }.count == pages)
    viewModel.resumeLoadingOlder()
    await viewModel.loadOlderWhileVisible()
    #expect(repository.calls.filter { $0 == .loadOlder }.count == 2 * pages)
    repository.finish()
    await task.value
  }

  @Test func aFailedPageShowsTheButton() async {
    let repository = FakeTimelineRepository()
    repository.failsOlder = true
    let viewModel = RoomContentViewModel(
      kind: .files, repository: repository, media: FakeMediaRepository())
    viewModel.pagePause = .zero
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    await waitUntil {
      await viewModel.loadOlderWhileVisible()
      return viewModel.isPaused
    }
    #expect(repository.calls.filter { $0 == .loadOlder }.count == 1)
    repository.finish()
    await task.value
  }
}
