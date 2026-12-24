import Domain
import DomainFakes
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

@testable import Room

private func picture(
  _ source: String, own: Bool = false, body: TimelineMessage.Body = .image(caption: nil),
  mimeType: String = "image/jpeg"
) -> TimelineMessage {
  TimelineMessage(
    eventId: "$\(source)", senderId: "@bob:example.org", senderName: "Bob", isOwn: own,
    date: .now, body: body, media: MediaReference(source: source, mimeType: mimeType))
}

private let never = MediaPreviewConfig(previews: .never)
private let privateOnly = MediaPreviewConfig(previews: .privateChats)

@MainActor
struct MediaPreviewTests {
  private let timeline = FakeTimelineRepository()
  private let media = FakeMediaRepository()

  private func room(_ previews: FakeMediaPreviewRepository) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: timeline, media: media,
      mediaPreviews: previews)
  }

  @Test(arguments: [
    (MediaPreviews.always, false, MessageMediaAccess.shown),
    (MediaPreviews.always, true, MessageMediaAccess.shown),
    (MediaPreviews.privateChats, false, MessageMediaAccess.blurred),
    (MediaPreviews.privateChats, true, MessageMediaAccess.shown),
    (MediaPreviews.never, false, MessageMediaAccess.blurred),
    (MediaPreviews.never, true, MessageMediaAccess.blurred),
  ])
  func thePolicyAndTheJoinRuleDecide(
    previews: MediaPreviews, isPrivate: Bool, expected: MessageMediaAccess
  ) async {
    timeline.privateJoinRule = isPrivate
    let viewModel = room(FakeMediaPreviewRepository(MediaPreviewConfig(previews: previews)))
    await viewModel.loadRoomPrivacy()

    for body in [TimelineMessage.Body.image(caption: nil), .video(caption: nil), .sticker("cat")] {
      #expect(viewModel.mediaAccess(to: picture("a", body: body)) == expected)
    }
  }

  @Test func ownMediaAndFilesAreAlwaysShown() {
    let viewModel = room(FakeMediaPreviewRepository(never))

    #expect(viewModel.mediaAccess(to: picture("a", own: true)) == .shown)
    #expect(viewModel.mediaAccess(to: picture("b", body: .file(name: "a.pdf"))) == .shown)
    #expect(viewModel.mediaAccess(to: picture("c")) == .blurred)
  }

  @Test func theLastKnownPolicyHidesBeforeAnythingLoads() {
    let viewModel = room(FakeMediaPreviewRepository(never))

    #expect(viewModel.mediaAccess(to: picture("a")) == .blurred)
  }

  @Test func anUnknownPolicyFetchesNothingUntilTheFirstAnswer() async {
    let previews = FakeMediaPreviewRepository(nil)
    let viewModel = room(previews)
    #expect(viewModel.mediaAccess(to: picture("a")) == .pending)
    #expect(viewModel.mediaAccess(to: picture("b", own: true)) == .shown)
    #expect(viewModel.shareable([picture("a")]).isEmpty)

    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { previews.followerCount == 1 }
    previews.change(to: .standard)

    await waitUntil { viewModel.mediaAccess(to: picture("a")) == .shown }
  }

  @Test func theJoinRuleIsAskedOnceThePolicyNeedsIt() async {
    timeline.privateJoinRule = true
    let previews = FakeMediaPreviewRepository(never)
    let viewModel = room(previews)
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { previews.followerCount == 1 }
    #expect(!viewModel.mediaGate.isPrivateRoom)

    previews.change(to: privateOnly)

    await waitUntil { viewModel.mediaAccess(to: picture("a")) == .shown }
  }

  @Test func aGifThatIsOffStaysAGifNoticeEvenWhenPreviewsAreOff() {
    let viewModel = room(FakeMediaPreviewRepository(never))
    viewModel.mediaGate.reveal([picture("a", mimeType: "image/gif")])

    #expect(
      viewModel.mediaGate.access(of: picture("a", mimeType: "image/gif"), gifsOff: true)
        == .hiddenGif)
  }

  @Test func showRevealsOneItemUntilTheChatIsLeft() {
    let viewModel = room(FakeMediaPreviewRepository(never))

    viewModel.mediaGate.reveal([picture("a")])
    #expect(viewModel.mediaAccess(to: picture("a")) == .shown)
    #expect(viewModel.mediaAccess(to: picture("b")) == .blurred)

    viewModel.leaveChat()
    #expect(viewModel.mediaAccess(to: picture("a")) == .blurred)
  }

  @Test func showRevealsAWholeAlbum() {
    let viewModel = room(FakeMediaPreviewRepository(never))
    let album = [picture("a"), picture("b")]

    viewModel.mediaGate.reveal(album)

    #expect(album.allSatisfy { viewModel.mediaAccess(to: $0) == .shown })
  }

  @Test func aChangeFromAnotherClientFlipsTheRows() async {
    let previews = FakeMediaPreviewRepository()
    let viewModel = room(previews)
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { previews.followerCount == 1 }
    #expect(viewModel.mediaAccess(to: picture("a")) == .shown)

    previews.change(to: never)
    await waitUntil { viewModel.mediaAccess(to: picture("a")) == .blurred }

    previews.change(to: .standard)
    await waitUntil { viewModel.mediaAccess(to: picture("a")) == .shown }
  }

  @Test func aHiddenPictureIsNotSharedOrSaved() {
    let viewModel = room(FakeMediaPreviewRepository(never))

    #expect(viewModel.shareable([picture("a"), picture("b", own: true)]).map(\.eventId) == ["$b"])
  }

  @Test func aHiddenPictureCausesNoMediaCall() async {
    let viewModel = room(FakeMediaPreviewRepository(never))
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 700))
    let hidden = picture("hidden-\(UUID().uuidString)")
    let shown = picture("shown-\(UUID().uuidString)", own: true)
    let host = UIHostingController(
      rootView: VStack {
        ForEach([hidden, shown], id: \.eventId) { message in
          if let reference = message.media {
            MessageMediaView(
              message: message, media: reference, width: 200, viewModel: viewModel)
          }
        }
      })
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }

    await waitUntil { media.requestedSources.contains(shown.media?.source ?? "") }
    #expect(!media.requestedSources.contains(hidden.media?.source ?? ""))

    viewModel.mediaGate.reveal([hidden])
    await waitUntil { media.requestedSources.contains(hidden.media?.source ?? "") }
  }

  @Test func theMediaListKeepsHiddenPicturesOutOfTheViewer() async {
    let tab = RoomContentViewModel(kind: .media, repository: timeline, media: media)
    tab.mediaGate = MediaGate(repository: FakeMediaPreviewRepository(privateOnly))
    let started = Task { await tab.start() }
    defer { started.cancel() }
    await waitUntil { timeline.isFollowingGifRule }
    timeline.publish([
      TimelineItem(id: "1", kind: .message(picture("a"))),
      TimelineItem(id: "2", kind: .message(picture("b", own: true))),
    ])

    await waitUntil { tab.entries.count == 2 }
    #expect(tab.pictures.map(\.id) == ["2"])
  }
}
