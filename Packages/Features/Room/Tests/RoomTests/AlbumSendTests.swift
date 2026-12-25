import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct AlbumSendTests {
  private func file(_ name: String, kind: OutgoingAttachment.Kind = .image(width: 1, height: 1))
    throws -> AttachmentLoader.Loaded
  {
    let folder = FileManager.default.temporaryDirectory.appending(path: "album-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: name)
    try TestMedia.png.write(to: url)
    return AttachmentLoader.Loaded(kind: kind, fileURL: url, mimeType: "image/png", size: 1)
  }

  private func sent(_ repository: FakeTimelineRepository) -> [OutgoingAttachment] {
    repository.calls.compactMap { call -> OutgoingAttachment? in
      if case .attachment(let attachment) = call { attachment } else { nil }
    }
  }

  @Test func picturesSentTogetherShareOneBatchIdAndTheReplyGoesWithTheFirst() async throws {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
    room.reply(
      to: TimelineMessage(
        eventId: "$q", senderId: "@bob", senderName: "Bob", isOwn: false, date: .now,
        body: .text("Photos?")))
    let pictures = [try file("a.png"), try file("b.png"), try file("c.png")]
    await room.send(batch: pictures, caption: "")
    let attachments = sent(repository)
    #expect(attachments.count == 3)
    let ids = Set(attachments.compactMap(\.batchId))
    #expect(ids.count == 1)
    #expect(ids.first.map { UUID(uuidString: $0) != nil } == true)
    #expect(ids.first == ids.first?.lowercased())
    #expect(attachments.map(\.replyTo) == ["$q", nil, nil])
  }

  @Test func aSinglePictureAndTheFilesOfABatchCarryNoBatchId() async throws {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
    await room.send(batch: [try file("a.png")], caption: "")
    await room.send(
      batch: [try file("b.png"), try file("c.png"), try file("d.pdf", kind: .file)], caption: "")
    #expect(sent(repository).map { $0.batchId != nil } == [false, true, true, false])
  }

  @Test(arguments: [(MediaQuality.optimised, 4096), (.original, 4400)])
  func theChosenQualityDecidesThePhotoThatIsSent(quality: MediaQuality, width: Int) async throws {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
    let url = try TestMedia.file(
      try TestMedia.noisePicture(.jpeg, width: 4400, height: 1500), named: "large.jpg")
    let item = AttachmentLoader.Loaded(
      kind: .image(width: 4400, height: 1500), fileURL: url, mimeType: "image/jpeg", size: 1)
    await room.send(batch: [item], caption: "", quality: quality)
    guard case .image(let sentWidth, _) = sent(repository).first?.kind else {
      Issue.record("no picture sent")
      return
    }
    #expect(sentWidth == width)
  }

  @Test func oneVisualItemAmongFilesIsNoAlbum() throws {
    let batch = [try file("a.png"), try file("b.pdf", kind: .file)]
    #expect(RoomViewModel.albumId(for: batch) == nil)
    let fixed = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!
    #expect(
      RoomViewModel.albumId(for: [try file("a.png"), try file("b.png")], make: { fixed })
        == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
  }

  @Test func anUploadShowsItsProgressAndThenClearsIt() async throws {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
    repository.reportedUploadProgress = [0.25, 0.5]
    let gate = AsyncStream<Void>.makeStream()
    repository.beforeAttachmentSent = {
      for await _ in gate.stream { break }
    }
    let items = [try file("a.png"), try file("b.png")]
    let sending = Task { await room.send(batch: [items[0]], caption: "") }
    while room.uploadProgress != 0.5 { await Task.yield() }
    gate.continuation.yield()
    gate.continuation.finish()
    await sending.value
    #expect(room.uploadProgress == nil)
    AttachmentLoader.remove(items[1])
  }

  @Test func theProgressOfABatchNeverGoesBack() async throws {
    let repository = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
    repository.reportedUploadProgress = [0.5]
    let gate = AsyncStream<Void>.makeStream()
    repository.beforeAttachmentSent = {
      for await _ in gate.stream { break }
    }
    let items = [
      try file("a.png"), try file("b.pdf", kind: .file), try file("c.png"),
    ]
    let sending = Task { await room.send(batch: items, caption: "") }
    var seen: [Double] = []
    for expected in [1.0 / 6, 0.5, 5.0 / 6] {
      while abs((room.uploadProgress ?? 0) - expected) > 0.001 { await Task.yield() }
      seen.append(room.uploadProgress ?? 0)
      gate.continuation.yield()
    }
    await sending.value
    #expect(seen == seen.sorted())
    #expect(room.uploadProgress == nil)
  }

  @Test(arguments: [true, false])
  func theCopiesInTheAccountsFolderAreDeletedWhetherTheSendSucceedsOrNot(succeeds: Bool)
    async throws
  {
    let repository = FakeTimelineRepository()
    let media = FakeMediaRepository()
    let room = RoomViewModel(roomId: "!r", roomName: "Team", repository: repository, media: media)
    if !succeeds { repository.actionResult = .failure(.uploadFailed) }
    let source = try file("a.png")
    defer { AttachmentLoader.remove(source) }
    let items = try (0..<2).map { _ in
      try #require(
        AttachmentLoader.load(document: source.fileURL, in: room.outgoingDirectory))
    }
    for item in items {
      #expect(item.fileURL.path.hasPrefix(media.outgoingDirectory.path))
    }
    await room.send(batch: items, caption: "")
    let left = try FileManager.default.contentsOfDirectory(
      atPath: media.outgoingDirectory.path(percentEncoded: false))
    #expect(left.isEmpty)
  }
}
