import Domain
import DomainFakes
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

private let lowData = NetworkConditions(isConstrained: true)
private let cellular = NetworkConditions(isExpensive: true)

private func picture(
  _ source: String, own: Bool = false, date: Date = Date(timeIntervalSince1970: 0),
  body: TimelineMessage.Body = .image(caption: nil)
) -> TimelineMessage {
  TimelineMessage(
    eventId: "$\(source)", senderId: "@bob:example.org", senderName: "Bob", isOwn: own,
    date: date, body: body, media: MediaReference(source: source, mimeType: "image/jpeg"))
}

@MainActor
struct DataSaverRoomTests {
  private let saver = DataSaver()

  private func room(
    previews: FakeMediaPreviewRepository? = nil, linkPreviews: (any LinkPreviewRepository)? = nil,
    details: FakeRoomDetailsRepository? = nil
  ) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository(), details: details, linkPreviews: linkPreviews,
      mediaPreviews: previews, dataSaver: saver)
  }

  @Test func wifiAndNormalCellularLoadAsBefore() {
    #expect(room().mediaAccess(to: picture("a")) == .shown)
    saver.update(cellular)
    #expect(room().mediaAccess(to: picture("a")) == .shown)
  }

  @Test func lowDataModeHoldsPicturesVideosAndStickersButNotFiles() {
    saver.update(lowData)
    let viewModel = room()

    for body in [TimelineMessage.Body.image(caption: nil), .video(caption: nil), .sticker("cat")] {
      #expect(viewModel.mediaAccess(to: picture("a", body: body)) == .needsDownload)
    }
    #expect(viewModel.mediaAccess(to: picture("b", body: .file(name: "a.pdf"))) == .shown)
  }

  @Test func aTapLoadsAndItStaysLoadedInAnotherRoomScreen() {
    saver.autoDownload = .never
    let viewModel = room()

    viewModel.mediaGate.download([picture("a")])

    #expect(viewModel.mediaAccess(to: picture("a")) == .shown)
    #expect(room().mediaAccess(to: picture("a")) == .shown)
    #expect(viewModel.mediaAccess(to: picture("b")) == .needsDownload)
  }

  @Test func whatWasShownIsNotDroppedWhenTheNetworkChanges() async {
    let viewModel = room()
    let following = Task { await viewModel.mediaGate.followNetwork() }
    defer { following.cancel() }
    viewModel.mediaGate.keep("a")

    saver.update(lowData)
    await waitUntil { viewModel.mediaGate.network.conditions == lowData }

    #expect(viewModel.mediaAccess(to: picture("a")) == .shown)
    #expect(viewModel.mediaAccess(to: picture("b")) == .needsDownload)

    saver.update(NetworkConditions())
    await waitUntil { viewModel.mediaAccess(to: picture("b")) == .shown }
  }

  @Test func aPictureJustSentIsNotHeld() {
    saver.update(lowData)

    #expect(room().mediaAccess(to: picture("a", own: true, date: .now)) == .shown)
    #expect(room().mediaAccess(to: picture("b", own: true)) == .needsDownload)
  }

  @Test func hiddenMediaWinsAndShowingItAlsoLoadsIt() {
    saver.update(lowData)
    let viewModel = room(
      previews: FakeMediaPreviewRepository(MediaPreviewConfig(previews: .never)))
    #expect(viewModel.mediaAccess(to: picture("a")) == .blurred)

    viewModel.mediaGate.reveal([picture("a")])

    #expect(viewModel.mediaAccess(to: picture("a")) == .shown)
  }

  @Test func aHeldPictureCanStillBeSharedOrCopiedOnRequest() {
    saver.update(lowData)

    #expect(room().mediaAccess(to: picture("a")).isPermitted)
    #expect(!room().shareable([picture("a")]).isEmpty)
  }

  @Test func lowDataModeAsksForNoLinkPreview() async {
    saver.update(lowData)
    let previews = CountingPreviews()

    await room(linkPreviews: previews).loadLinkPreview(of: URL(string: "https://twake.app")!)

    #expect(previews.asked == 0)
  }

  @Test func lowDataModePausesPresence() async {
    saver.update(lowData)
    let details = FakeRoomDetailsRepository()

    await room(details: details).refreshPresence(of: "@bob:example.org")

    #expect(details.presenceCalls.isEmpty)
  }

  @Test func lowDataModeShowsNoOldPresence() {
    saver.update(lowData)
    let viewModel = room()
    viewModel.presenceLine = "online"
    viewModel.presenceDots["@bob:example.org"] = .online

    #expect(viewModel.headerSubtitle == nil)
    #expect(viewModel.presenceDot(of: "@bob:example.org") == nil)
  }

  @Test func theViewerLoadsOnlyThePageOnScreenWhenMediaIsHeld() {
    func loads(_ position: Int, preloads: Bool, isLoaded: Bool = false) -> Bool {
      AlbumPages.loads(position, current: 1, count: 4, preloads: preloads, isLoaded: isLoaded)
    }

    #expect(loads(0, preloads: true))
    #expect(loads(1, preloads: false))
    #expect(!loads(0, preloads: false))
    #expect(loads(0, preloads: false, isLoaded: true))
    #expect(!loads(3, preloads: true, isLoaded: true))
  }
}

private final class CountingPreviews: LinkPreviewRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var asked: Int { lock.withLock { count } }

  func preview(of url: URL, inRoom roomId: String) async -> LinkPreview? {
    lock.withLock { count += 1 }
    return nil
  }
}
