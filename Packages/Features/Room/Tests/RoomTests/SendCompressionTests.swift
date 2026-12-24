import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
@Suite(.serialized)
struct SendCompressionTests {
  private let repository = FakeTimelineRepository()
  private let media = FakeMediaRepository()

  private func room() -> RoomViewModel {
    RoomViewModel(roomId: "!r", roomName: "Team", repository: repository, media: media)
  }

  private func message(_ eventId: String) -> TimelineMessage {
    TimelineMessage(
      eventId: eventId, senderId: "@bob", senderName: "Bob", isOwn: false, date: .now,
      body: .text("Clip?"))
  }

  private func clip() async throws -> AttachmentLoader.Loaded {
    let file = try await TestMedia.video(
      .mov, marked: false, width: 2048, height: 1152, frames: 8)
    return AttachmentLoader.video(at: file)
  }

  private func picture() throws -> AttachmentLoader.Loaded {
    let file = try TestMedia.file(TestMedia.png, named: "a.png")
    return AttachmentLoader.Loaded(
      kind: .image(width: 1, height: 1), fileURL: file, mimeType: "image/png", size: 1)
  }

  private var sent: [OutgoingAttachment] {
    repository.calls.compactMap { call -> OutgoingAttachment? in
      if case .attachment(let attachment) = call { attachment } else { nil }
    }
  }

  private func encoding(_ room: RoomViewModel) async throws {
    for _ in 0..<12_000 where room.compressionProgress == nil {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(room.compressionProgress != nil)
  }

  private func leftovers() -> [String] {
    (try? FileManager.default.contentsOfDirectory(
      atPath: media.outgoingDirectory.path(percentEncoded: false))) ?? []
  }

  @Test func aSendIsHeldFromItsPreparationUntilItsUploadEnded() async throws {
    let (upload, finishUpload) = AsyncStream<Void>.makeStream()
    repository.beforeAttachmentSent = { for await _ in upload {} }
    let room = room()
    let items = [try await clip()]
    let sending = Task { await room.send(batch: items, caption: "") }
    try await encoding(room)
    #expect(repository.heldSends == 1)

    for _ in 0..<12_000 where sent.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(sent.count == 1)
    #expect(repository.heldSends == 1)

    finishUpload.finish()
    await sending.value
    #expect(repository.heldSends == 0)
  }

  @Test func cancellingSendsNothingAndGivesTheCaptionAndTheReplyBack() async throws {
    let room = room()
    room.reply(to: message("$a"))
    let reply = room.composerMode
    let items = [try picture(), try await clip(), try picture()]
    let sending = Task { await room.send(batch: items, caption: "Look") }
    try await encoding(room)
    room.cancelCompression()
    await sending.value

    #expect(sent.isEmpty)
    #expect(room.draft == "Look")
    #expect(room.composerMode == reply)
    #expect(room.compressionProgress == nil)
    #expect(items.allSatisfy { !FileManager.default.fileExists(atPath: $0.fileURL.path) })
    #expect(leftovers().isEmpty)
  }

  @Test func theReplyIsTheOneChosenWhenSendWasTapped() async throws {
    let room = room()
    room.reply(to: message("$a"))
    let items = [try await clip()]
    let sending = Task { await room.send(batch: items, caption: "") }
    try await encoding(room)
    room.reply(to: message("$b"))
    let later = room.composerMode
    await sending.value

    #expect(sent.map(\.replyTo) == ["$a"])
    #expect(room.composerMode == later)
  }

  @Test func leavingTheRoomDuringAnEncodeKeepsTheTimelineOpenUntilTheSendEnds() async throws {
    let room = room()
    let screen = Task { await room.start() }
    let items = [try await clip()]
    let sending = Task { await room.send(batch: items, caption: "") }
    try await encoding(room)
    screen.cancel()
    await sending.value
    await screen.value

    let calls = repository.calls
    let upload = calls.firstIndex { if case .attachment = $0 { true } else { false } }
    let close = calls.firstIndex { if case .close = $0 { true } else { false } }
    #expect(try #require(upload) < (try #require(close)))
  }

  @Test func cancellingASharedBatchStopsAllOfItAndStillFinishesTheShare() async throws {
    let room = room()
    let files = [try await clip().fileURL, try picture().fileURL]
    var isDone = false
    let share = IncomingShare(text: nil, files: files) { isDone = true }
    let sending = Task { await room.apply(share) }
    try await encoding(room)
    room.cancelCompression()
    await sending.value

    #expect(sent.isEmpty)
    #expect(isDone)
    #expect(leftovers().isEmpty)
  }

  @Test func cancellingStopsOnlyTheSendWhoseProgressIsShown() async throws {
    let room = room()
    let items = [try await clip(), try await clip()]
    let first = Task { await room.send(batch: [items[0]], caption: "First") }
    let second = Task { await room.send(batch: [items[1]], caption: "Second") }
    for _ in 0..<12_000 where room.compressions.count < 2 {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(room.compressions.count == 2)
    room.cancelCompression()
    await first.value
    await second.value

    #expect(sent.count == 1)
    #expect(["First", "Second"].contains(room.draft))
    #expect(sent.first?.caption != room.draft)
  }

  @Test(arguments: [("", "Look"), ("typed since", "typed since")])
  func aLateCloseNeverReplacesANewerDraft(stored: String, expected: String) async throws {
    let room = room()
    repository.actionResult = .failure(.uploadFailed)
    let gate = AsyncStream<Void>.makeStream()
    repository.beforeAttachmentSent = {
      for await _ in gate.stream { break }
    }
    let screen = Task { await room.start() }
    let items = [try picture()]
    let sending = Task { await room.send(batch: items, caption: "Look") }
    for _ in 0..<12_000 where sent.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(!sent.isEmpty)
    screen.cancel()
    for _ in 0..<12_000 where repository.savedDrafts.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(!repository.savedDrafts.isEmpty)
    repository.draft = stored.isEmpty ? nil : stored
    gate.continuation.yield()
    gate.continuation.finish()
    await sending.value
    await screen.value

    #expect(repository.draft == expected)
  }

  @Test func aFailedSendGivesTheCaptionAndTheReplyBack() async throws {
    let room = room()
    repository.actionResult = .failure(.uploadFailed)
    room.reply(to: message("$a"))
    let reply = room.composerMode
    await room.send(batch: [try picture()], caption: "Look")

    #expect(room.draft == "Look")
    #expect(room.composerMode == reply)
  }
}
