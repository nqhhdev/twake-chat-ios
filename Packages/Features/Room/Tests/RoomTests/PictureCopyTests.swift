import Domain
import DomainFakes
import Foundation
import ImageIO
import RoomTestSupport
import Testing
import UniformTypeIdentifiers

@testable import Room

@MainActor
private final class FakePasteboard: PasteboardWriting {
  private(set) var written: [(data: Data, type: String)] = []

  func write(_ data: Data, type: String) {
    written.append((data, type))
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

    await viewModel.copyPicture([message(mimeType: "application/octet-stream")], to: pasteboard)

    #expect(pasteboard.written.map(\.type) == [type.identifier])
    #expect(pasteboard.written.map(\.data) == [original])
    #expect(media.requestedSources == ["a"])
    #expect(viewModel.toast == PictureCopyOutcome.copied.text)
    #expect(!viewModel.isPreparingShare)
  }

  @Test func aFailedDownloadOrBytesThatAreNoPictureSaySo() async {
    let viewModel = room()
    media.result = .failure(.downloadFailed)
    await viewModel.copyPicture([message()], to: pasteboard)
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

  @Test func aPictureOffersCopyPictureAndKeepsCopyForItsCaption() {
    let viewModel = room()
    let plain = actions([message()], in: viewModel)
    #expect(plain.contains(.copyPicture))
    #expect(!plain.contains(.copy))

    let captioned = actions([message(.image(caption: "Sea"))], in: viewModel)
    #expect(captioned.contains(.copy))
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
    await viewModel.copyPicture([hidden], to: pasteboard)
    #expect(media.requestedSources.isEmpty)
    #expect(pasteboard.written.isEmpty)

    viewModel.mediaGate.reveal([hidden])
    #expect(actions([hidden], in: viewModel).contains(.copyPicture))
    await viewModel.copyPicture([hidden], to: pasteboard)
    #expect(pasteboard.written.count == 1)
  }

  @Test func aGifHiddenBecauseGifsAreOffCannotBeCopied() async {
    let viewModel = room()
    #expect(viewModel.gifsOff)
    let gif = message(mimeType: "image/gif")

    #expect(!actions([gif], in: viewModel).contains(.copyPicture))
    await viewModel.copyPicture([gif], to: pasteboard)
    #expect(media.requestedSources.isEmpty)
    #expect(pasteboard.written.isEmpty)
  }
}
