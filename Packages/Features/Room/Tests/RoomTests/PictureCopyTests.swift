import Domain
import DomainFakes
import DomainTestSupport
import Foundation
import ImageIO
import RoomTestSupport
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Room

@MainActor
private final class FakePasteboard: PasteboardWriting {
  private(set) var written: [(data: Data, type: String)] = []
  private(set) var changeCount = 0

  func write(_ data: Data, type: String) {
    written.append((data, type))
    changeCount += 1
  }

  func copiedElsewhere() {
    changeCount += 1
  }
}

private final class HeldMedia: MediaRepository, Sendable {
  private let asked = Mutex(0)
  private let gate = AsyncStream.makeStream(of: Void.self)
  private let picture: Data
  let outgoingDirectory = OutgoingFiles.directory(for: "test-copy")

  init(_ picture: Data) {
    self.picture = picture
  }

  var calls: Int { asked.withLock { $0 } }

  func release() {
    gate.continuation.finish()
  }

  func content(_ media: MediaReference) async throws(MediaError) -> Data {
    asked.withLock { $0 += 1 }
    await Task.detached { [stream = gate.stream] in
      for await _ in stream {}
    }.value
    return picture
  }

  func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError) -> Data
  {
    throw .downloadFailed
  }

  func file(_ media: MediaReference, filename: String) async throws(MediaError) -> DownloadedMedia {
    throw .downloadFailed
  }
}

private func bytes(_ type: UTType) throws -> Data {
  let context = try #require(
    CGContext(
      data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  let image = try #require(context.makeImage())
  let data = NSMutableData()
  let destination = try #require(
    CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  try #require(CGImageDestinationFinalize(destination))
  return data as Data
}

private func message(
  _ body: TimelineMessage.Body = .image(caption: nil), id: String = "a",
  mimeType: String = "image/jpeg", size: Int? = nil
) -> TimelineMessage {
  TimelineMessage(
    eventId: "$\(id)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
    body: body, media: MediaReference(source: id, mimeType: mimeType, size: size))
}

@MainActor
struct PictureCopyTests {
  private let media = FakeMediaRepository()
  private let pasteboard = FakePasteboard()

  private func room(previews: MediaPreviews = .always) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: FakeTimelineRepository(),
      media: media,
      mediaPreviews: FakeMediaPreviewRepository(MediaPreviewConfig(previews: previews)))
  }

  private func actions(_ messages: [TimelineMessage], in room: RoomViewModel)
    -> [MessageActionKind]
  {
    MessageActionPages.make(room.menuContext(for: messages[0], media: messages)).flatMap { $0 }
  }

  @Test(arguments: [UTType.jpeg, .png, .gif])
  func copyWritesTheOriginalBytesWithTheirOwnType(type: UTType) async throws {
    let original = try bytes(type)
    media.result = .success(original)
    let viewModel = room()

    let copied = message(mimeType: "application/octet-stream")
    await viewModel.startPictureCopy([copied], to: pasteboard)?.value

    #expect(pasteboard.written.map(\.type) == [type.identifier])
    #expect(pasteboard.written.map(\.data) == [original])
    #expect(media.requestedSources == ["a"])
    #expect(viewModel.toast == PictureCopyOutcome.copied.text)
    #expect(!viewModel.isPreparingShare)
  }

  @Test func aFailedDownloadOrBytesThatAreNoPictureSaySo() async {
    let viewModel = room()
    media.result = .failure(.downloadFailed)
    await viewModel.startPictureCopy([message()], to: pasteboard)?.value
    #expect(viewModel.errorMessage == PictureCopyOutcome.failed.text)

    media.result = .success(Data("text".utf8))
    let outcome = await PictureCopy.copy(
      MediaReference(source: "a"), from: media, to: pasteboard)
    #expect(outcome == .failed)
    #expect(pasteboard.written.isEmpty)
  }

  @Test func aPictureOverTheLimitIsNotCopied() async throws {
    let original = try bytes(.png)
    media.result = .success(original)

    let declared = await PictureCopy.copy(
      MediaReference(source: "a", size: 11), from: media, to: pasteboard, sizeLimit: 10)
    #expect(declared == .tooLarge)
    #expect(media.requestedSources.isEmpty)

    let real = await PictureCopy.copy(
      MediaReference(source: "a"), from: media, to: pasteboard, sizeLimit: original.count - 1)
    #expect(real == .tooLarge)
    #expect(pasteboard.written.isEmpty)
  }

  @Test func aPictureOffersCopyPictureAndCopyCaptionForItsCaption() {
    let viewModel = room()
    let plain = actions([message()], in: viewModel)
    #expect(plain.contains(.copyPicture))
    #expect(!plain.contains(.copy))

    let captioned = actions([message(.image(caption: "Sea"))], in: viewModel)
    #expect(captioned.contains(.copyCaption))
    #expect(captioned.contains(.copyPicture))
  }

  @Test(arguments: [
    TimelineMessage.Body.video(caption: nil), .file(name: "a.png"), .audio(caption: nil),
    .sticker("cat"), .text("Hi"),
  ])
  func nothingButAPictureOffersCopyPicture(body: TimelineMessage.Body) {
    #expect(!actions([message(body)], in: room()).contains(.copyPicture))
  }

  @Test func anAlbumOffersNoCopyPictureInItsMenu() {
    let album = [message(), message(id: "b")]
    #expect(!actions(album, in: room()).contains(.copyPicture))
  }

  @Test func aHiddenPictureCannotBeCopiedUntilItIsShown() async throws {
    media.result = .success(try bytes(.png))
    let viewModel = room(previews: .never)
    let hidden = message()

    #expect(!actions([hidden], in: viewModel).contains(.copyPicture))
    await viewModel.startPictureCopy([hidden], to: pasteboard)?.value
    #expect(media.requestedSources.isEmpty)
    #expect(pasteboard.written.isEmpty)

    viewModel.mediaGate.reveal([hidden])
    #expect(actions([hidden], in: viewModel).contains(.copyPicture))
    await viewModel.startPictureCopy([hidden], to: pasteboard)?.value
    #expect(pasteboard.written.count == 1)
  }

  @Test func aGifHiddenBecauseGifsAreOffCannotBeCopied() async {
    let viewModel = room()
    #expect(viewModel.gifsOff)
    let gif = message(mimeType: "image/gif")

    #expect(!actions([gif], in: viewModel).contains(.copyPicture))
    await viewModel.startPictureCopy([gif], to: pasteboard)?.value
    #expect(media.requestedSources.isEmpty)
    #expect(pasteboard.written.isEmpty)
  }

  private func held() async throws -> (
    HeldMedia, RoomViewModel, Task<Void, Never>
  ) {
    let media = HeldMedia(try bytes(.png))
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: FakeTimelineRepository(),
      media: media)
    let task = try #require(viewModel.startPictureCopy([message()], to: pasteboard))
    await waitUntil(within: .seconds(30)) { media.calls == 1 }
    return (media, viewModel, task)
  }

  @Test func closingTheChatCancelsTheCopy() async throws {
    let (media, viewModel, task) = try await held()

    viewModel.cancelPictureCopy()
    #expect(!viewModel.isPreparingShare)
    media.release()
    await task.value

    #expect(pasteboard.written.isEmpty)
    #expect(viewModel.toast == nil)
    #expect(viewModel.errorMessage == nil)
  }

  @Test func closingTheViewerCancelsItsCopy() async throws {
    let media = HeldMedia(try bytes(.png))
    let copier = PictureCopier()
    var outcomes = 0
    let started = copier.start(
      MediaReference(source: "a"), from: media, to: pasteboard, stillAllowed: { true },
      finished: { _ in outcomes += 1 })
    let task = try #require(started)
    await waitUntil(within: .seconds(30)) { media.calls == 1 }

    copier.cancel()
    media.release()
    await task.value

    #expect(pasteboard.written.isEmpty)
    #expect(outcomes == 0)
    #expect(!copier.isCopying)
  }

  @Test func aLateDownloadLeavesWhatWasCopiedSince() async throws {
    let (media, viewModel, task) = try await held()

    pasteboard.copiedElsewhere()
    media.release()
    await task.value

    #expect(pasteboard.written.isEmpty)
    #expect(viewModel.toast == nil)
    #expect(!viewModel.isPreparingShare)
  }

  @Test func aPictureDeletedWhileItDownloadsIsNotCopied() async throws {
    let timeline = FakeTimelineRepository()
    let media = HeldMedia(try bytes(.png))
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: timeline, media: media)
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil(within: .seconds(30)) { timeline.calls.contains(.open) }
    let task = try #require(viewModel.startPictureCopy([message()], to: pasteboard))
    await waitUntil(within: .seconds(30)) { media.calls == 1 }

    let deleted = message(.redacted)
    timeline.publish([TimelineItem(id: "$a", kind: .message(deleted))])
    await waitUntil(within: .seconds(30)) { !viewModel.mayCopyPicture(message()) }
    media.release()
    await task.value

    #expect(pasteboard.written.isEmpty)
  }

  @Test func aPictureNoLongerShownWhenItArrivesIsNotCopied() async throws {
    let media = HeldMedia(try bytes(.png))
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: FakeTimelineRepository(),
      media: media,
      mediaPreviews: FakeMediaPreviewRepository(MediaPreviewConfig(previews: .never)))
    viewModel.mediaGate.reveal([message()])
    let task = try #require(viewModel.startPictureCopy([message()], to: pasteboard))
    await waitUntil(within: .seconds(30)) { media.calls == 1 }

    viewModel.mediaGate.hideRevealed()
    media.release()
    await task.value

    #expect(pasteboard.written.isEmpty)
  }

  @Test func copyPictureIsNotOfferedWhileAShareIsPreparing() {
    let viewModel = room()
    viewModel.isPreparingShare = true

    #expect(!actions([message()], in: viewModel).contains(.copyPicture))
    #expect(viewModel.startPictureCopy([message()], to: pasteboard) == nil)
  }
}
