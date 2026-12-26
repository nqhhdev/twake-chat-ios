import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing
import os

@testable import Room

private final class HeldPreparations: Sendable {
  private let held = OSAllocatedUnfairLock(
    initialState: [URL: CheckedContinuation<Void, Never>]())

  var files: Set<URL> { held.withLock { Set($0.keys) } }

  func hold(_ file: URL) async {
    await withCheckedContinuation { continuation in
      held.withLock { $0[file] = continuation }
    }
  }

  func release(_ file: URL) {
    held.withLock { $0.removeValue(forKey: file) }?.resume()
  }

  func releaseAll() {
    files.forEach(release)
  }
}

@MainActor
@Suite(.serialized)
struct SendCompressionTests {
  private let repository = FakeTimelineRepository()
  private let media = FakeMediaRepository()

  private func room() -> RoomViewModel {
    let room = RoomViewModel(roomId: "!r", roomName: "Team", repository: repository, media: media)
    room.cancelClock = TestClock()
    return room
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

  private func heldClip() throws -> AttachmentLoader.Loaded {
    AttachmentLoader.video(at: try TestMedia.file(Data("movie".utf8), named: "a.mov"))
  }

  private func holdVideos(of room: RoomViewModel) -> HeldPreparations {
    let held = HeldPreparations()
    room.prepareMedia = { file, kind, mimeType, size, quality, directory, progress in
      guard file.pathExtension == "mov" else {
        return try await MediaPreparer.prepare(
          file, kind: kind, mimeType: mimeType, size: size, quality: quality, in: directory,
          progress: progress)
      }
      progress(0.5)
      await held.hold(file)
      let folder = directory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let copy = folder.appending(path: "a.mp4")
      try Data("encoded".utf8).write(to: copy)
      return MediaPreparer.Prepared(
        kind: kind, fileURL: copy, mimeType: "video/mp4", size: 7, isCopy: true)
    }
    return held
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

  private func encoding(_ room: RoomViewModel, held: HeldPreparations) async throws {
    await waitUntil { room.compressionProgress != nil && !held.files.isEmpty }
    try #require(!held.files.isEmpty)
  }

  private func leftovers() -> [String] {
    (try? FileManager.default.contentsOfDirectory(
      atPath: media.outgoingDirectory.path(percentEncoded: false))) ?? []
  }

  @Test func aRealVideoIsEncodedAndSent() async throws {
    let room = room()
    let items = [try await clip()]
    await room.send(batch: items, caption: "Look")

    #expect(sent.map(\.caption) == ["Look"])
    #expect(room.draft == "")
    #expect(room.compressionProgress == nil)
    #expect(repository.heldSends == 0)
    #expect(!FileManager.default.fileExists(atPath: items[0].fileURL.path))
    #expect(leftovers().isEmpty)
  }

  @Test(arguments: [false, true])
  func aCancelOfARealEncodeStopsTheSendOrComesTooLate(isAfterTheEnd: Bool) async throws {
    let room = room()
    room.cancelClock = ContinuousClock()
    let items = [try await clip()]
    var isDone = false
    let sending = Task {
      await room.send(batch: items, caption: "Look")
      isDone = true
    }
    await waitUntil { isDone || (!isAfterTheEnd && room.compressionProgress != nil) }
    room.cancelCompression()
    await sending.value

    if sent.isEmpty {
      #expect(!isAfterTheEnd)
      #expect(room.draft == "Look")
    } else {
      #expect(sent.map(\.caption) == ["Look"])
      #expect(room.draft == "")
    }
    #expect(room.compressionProgress == nil)
    #expect(repository.heldSends == 0)
    #expect(!FileManager.default.fileExists(atPath: items[0].fileURL.path))
  }

  @Test func aSendIsHeldFromItsPreparationUntilItsUploadEnded() async throws {
    let (upload, finishUpload) = AsyncStream<Void>.makeStream()
    repository.beforeAttachmentSent = { for await _ in upload {} }
    let room = room()
    let held = holdVideos(of: room)
    let items = [try heldClip()]
    let sending = Task { await room.send(batch: items, caption: "") }
    try await encoding(room, held: held)
    #expect(repository.heldSends == 1)
    #expect(sent.isEmpty)

    held.releaseAll()
    await waitUntil { !sent.isEmpty }
    #expect(sent.count == 1)
    #expect(repository.heldSends == 1)

    finishUpload.finish()
    await sending.value
    #expect(repository.heldSends == 0)
  }

  @Test func cancellingSendsNothingAndGivesTheCaptionAndTheReplyBack() async throws {
    let room = room()
    let held = holdVideos(of: room)
    room.reply(to: message("$a"))
    let reply = room.composerMode
    let items = [try picture(), try heldClip(), try picture()]
    let sending = Task { await room.send(batch: items, caption: "Look") }
    try await encoding(room, held: held)
    room.cancelCompression()
    held.releaseAll()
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
    let held = holdVideos(of: room)
    room.reply(to: message("$a"))
    let items = [try heldClip()]
    let sending = Task { await room.send(batch: items, caption: "") }
    try await encoding(room, held: held)
    room.reply(to: message("$b"))
    let later = room.composerMode
    held.releaseAll()
    await sending.value

    #expect(sent.map(\.replyTo) == ["$a"])
    #expect(room.composerMode == later)
  }

  @Test func leavingTheRoomDuringAnEncodeKeepsTheTimelineOpenUntilTheSendEnds() async throws {
    let room = room()
    let held = holdVideos(of: room)
    let screen = Task { await room.start() }
    await waitUntil { repository.calls.contains(.open) }
    let items = [try heldClip()]
    let sending = Task { await room.send(batch: items, caption: "") }
    try await encoding(room, held: held)
    screen.cancel()
    await waitUntil { !repository.savedDrafts.isEmpty }
    #expect(!repository.calls.contains { if case .close = $0 { true } else { false } })
    held.releaseAll()
    await sending.value
    await screen.value

    let calls = repository.calls
    let upload = calls.firstIndex { if case .attachment = $0 { true } else { false } }
    let close = calls.firstIndex { if case .close = $0 { true } else { false } }
    #expect(try #require(upload) < (try #require(close)))
  }

  @Test func cancellingASharedBatchStopsAllOfItAndStillFinishesTheShare() async throws {
    let room = room()
    let held = holdVideos(of: room)
    let files = [try heldClip().fileURL, try picture().fileURL]
    var isDone = false
    let share = IncomingShare(text: nil, files: files) { isDone = true }
    let sending = Task { await room.apply(share) }
    try await encoding(room, held: held)
    room.cancelCompression()
    held.releaseAll()
    await sending.value

    #expect(sent.isEmpty)
    #expect(isDone)
    #expect(leftovers().isEmpty)
  }

  @Test func cancellingStopsOnlyTheSendWhoseProgressIsShown() async throws {
    let room = room()
    let held = HeldPreparations()
    let items = [try picture(), try picture()]
    let shownFile = items[0].fileURL
    room.prepareMedia = { file, kind, mimeType, size, _, _, progress in
      progress(file == shownFile ? 0.25 : 0.75)
      await held.hold(file)
      return MediaPreparer.Prepared(
        kind: kind, fileURL: file, mimeType: mimeType, size: size, isCopy: false)
    }
    let first = Task { await room.send(batch: [items[0]], caption: "First") }
    await waitUntil { room.compressionProgress == 0.25 }
    let second = Task { await room.send(batch: [items[1]], caption: "Second") }
    await waitUntil { room.compressions.count == 2 && held.files.count == 2 }
    #expect(room.compressionProgress == 0.25)

    room.cancelCompression()
    held.release(items[0].fileURL)
    await first.value

    #expect(sent.isEmpty)
    #expect(room.draft == "First")
    #expect(room.compressionProgress == 0.75)

    held.release(items[1].fileURL)
    await second.value

    #expect(sent.map(\.caption) == ["Second"])
    #expect(room.draft == "First")
  }

  @Test func cancellingReturnsEvenWhenThePreparationNeverEnds() async throws {
    let room = room()
    let clock = TestClock()
    room.cancelClock = clock
    let held = HeldPreparations()
    let folder = media.outgoingDirectory.appending(path: UUID().uuidString)
    let copy = folder.appending(path: "a.png")
    let isWritten = OSAllocatedUnfairLock(initialState: false)
    room.prepareMedia = { file, kind, mimeType, size, _, _, progress in
      progress(0)
      await held.hold(file)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try TestMedia.png.write(to: copy)
      isWritten.withLock { $0 = true }
      return MediaPreparer.Prepared(
        kind: kind, fileURL: copy, mimeType: mimeType, size: size, isCopy: true)
    }
    let item = try picture()
    var isDone = false
    let sending = Task {
      await room.send(batch: [item], caption: "Look")
      isDone = true
    }
    await waitUntil { room.compressionProgress != nil && !held.files.isEmpty }

    room.cancelCompression()
    await waitUntil { clock.sleeperCount == 1 }
    #expect(!isDone)
    clock.advance(by: RoomViewModel.cancelledPreparationGrace)
    await waitUntil { isDone }

    #expect(sent.isEmpty)
    #expect(room.draft == "Look")
    #expect(room.compressionProgress == nil)
    #expect(!FileManager.default.fileExists(atPath: item.fileURL.path))

    held.release(item.fileURL)
    await waitUntil { isWritten.withLock { $0 } }
    await waitUntil { !FileManager.default.fileExists(atPath: folder.path) }
    await sending.value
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
    await waitUntil { !sent.isEmpty }
    try #require(!sent.isEmpty)
    screen.cancel()
    await waitUntil { !repository.savedDrafts.isEmpty }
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
