import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

@testable import Room

@MainActor
struct RowObservationTests {
  @MainActor private final class Invalidations {
    var indices: [Int] = []
  }

  private func track(_ reads: [() -> Void]) -> Invalidations {
    let invalidations = Invalidations()
    for (index, read) in reads.enumerated() {
      withObservationTracking(read) {
        MainActor.assumeIsolated { invalidations.indices.append(index) }
      }
    }
    return invalidations
  }

  private func message(
    _ index: Int, sender: String = "@bob:example.org", body: TimelineMessage.Body? = nil
  ) -> TimelineMessage {
    TimelineMessage(
      eventId: "$\(index)", senderId: sender, senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: TimeInterval(index)),
      body: body ?? .text("Bonjour \(index)"))
  }

  private func room(
    repository: FakeTimelineRepository = FakeTimelineRepository(),
    media: FakeMediaRepository = FakeMediaRepository(),
    details: FakeRoomDetailsRepository? = nil
  ) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: media, details: details)
  }

  private func rows(_ messages: [TimelineMessage], in room: RoomViewModel) -> [() -> Void] {
    messages.map { message in
      {
        _ =
          MessageRow(
            message: message, position: .alone, isRead: false, bubbleWidth: 300, viewModel: room
          ).body
      }
    }
  }

  @Test func translatingOneMessageOfAHundredEvaluatesOnlyItsRow() {
    let room = room()
    let messages = (0..<100).map { message($0) }
    let target = messages[42]
    let steps: [() -> Void] = [
      { room.translate(target) },
      { room.finishTranslation(of: "$42", text: "Hello") },
      { room.showOriginal(target) },
      { room.translate(target) },
      { room.finishTranslation(of: "$42", text: nil) },
    ]
    for step in steps {
      let invalidations = track(rows(messages, in: room))
      step()
      #expect(invalidations.indices == [42])
    }
    #expect(room.canTranslate(target))
    #expect(room.errorMessage == "Could not translate this message.")
  }

  @Test func aTranscriptionChangesOnlyItsMessage() async {
    let room = room()
    room.transcriber = TranscriptionTests.Transcriber(result: .success("Noon"))
    let voices = (0..<20).map { index in
      TimelineMessage(
        eventId: "$\(index)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
        date: .now, body: .audio(caption: nil),
        media: MediaReference(source: "s\(index)", mimeType: "audio/mp4"))
    }
    let invalidations = track(voices.map { voice in { _ = room.transcription(of: voice) } })
    await room.transcribe(voices[7])
    #expect(invalidations.indices == [7])
    #expect(room.transcription(of: voices[7]) == .transcribed("Noon"))
    #expect(room.transcription(of: voices[8]) == nil)
  }

  @Test func aLoadedEmoteEvaluatesOnlyTheRowsThatShowIt() async {
    let media = FakeMediaRepository()
    media.result = .success(
      UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { $0.fill(.zero) })
    let room = room(media: media)
    let texts = (0..<10).map { index in
      var text = AttributedString(":e\(index):")
      text[EmoteAttribute.self] = "mxc://example.org/\(index)"
      return text
    }
    let invalidations = track(
      texts.map { text in { _ = EmoteText(text: text, viewModel: room).body } })
    await room.loadEmoteImage("mxc://example.org/3")
    #expect(room.emoteImage("mxc://example.org/3") != nil)
    #expect(invalidations.indices == [3])
  }

  @Test func aMemoryWarningKeepsTheEmotesOnScreenAndDropsTheOthers() async {
    let media = FakeMediaRepository()
    media.result = .success(
      UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { $0.fill(.zero) })
    let room = room(media: media)
    let shown = "mxc://example.org/shown"
    let gone = "mxc://example.org/gone"
    await room.loadEmoteImage(shown)
    await room.loadEmoteImage(gone)
    room.emotesAppeared([shown, gone])
    room.emotesAppeared([shown])
    room.emotesDisappeared([shown, gone])

    room.dropEmoteImagesOffScreen()

    #expect(room.emoteImage(shown) != nil)
    #expect(room.emoteImage(gone) == nil)
    await room.loadEmoteImage(gone)
    #expect(room.emoteImage(gone) != nil)
  }

  @Test func aPresenceChangeEvaluatesOnlyThatSendersRows() async {
    let details = FakeRoomDetailsRepository()
    details.presence = Presence(isOnline: true)
    let room = room(details: details)
    let messages = (0..<10).map { message($0, sender: "@user\($0):example.org") }
    let invalidations = track(rows(messages, in: room))
    await room.refreshPresence(of: "@user5:example.org")
    #expect(room.presenceDot(of: "@user5:example.org") == .online)
    #expect(invalidations.indices == [5])
  }

  private func publish(
    _ messages: [TimelineMessage], to repository: FakeTimelineRepository, in room: RoomViewModel
  ) async {
    let items = messages.map {
      TimelineItem(id: $0.eventId ?? "", kind: .message($0))
    }
    repository.publish(items)
    await waitUntil { room.state == .loaded(items) }
  }

  @Test func entriesOutliveARowThatLeavesAndGoWithARedactedMessage() async {
    let repository = FakeTimelineRepository()
    let room = room(repository: repository)
    room.transcriber = TranscriptionTests.Transcriber(result: .success("Noon"))
    let task = Task { await room.start() }
    await waitUntil { repository.calls.contains(.open) }
    let text = message(1)
    let voice = TimelineMessage(
      eventId: "$2", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .audio(caption: nil), media: MediaReference(source: "s", mimeType: "audio/mp4"))
    await publish([text, voice], to: repository, in: room)
    room.translate(text)
    room.finishTranslation(of: "$1", text: "Hello")
    await room.transcribe(voice)

    await publish([message(3)], to: repository, in: room)
    await publish([message(1, body: .text("Bonsoir")), voice], to: repository, in: room)
    #expect(room.translation(of: text) == nil)
    #expect(room.transcription(of: voice) == .transcribed("Noon"))
    #expect(room.translation(of: message(3)) == nil)

    let gone = TimelineMessage(
      eventId: "$2", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .redacted)
    await publish([message(1, body: .redacted), gone], to: repository, in: room)
    #expect(room.translation(of: text) == nil)
    #expect(room.transcription(of: voice) == nil)

    repository.finish()
    await task.value
  }

  private final class GatedTranscriber: VoiceTranscribing, @unchecked Sendable {
    let (started, begin) = AsyncStream<Void>.makeStream()
    let (answers, answer) = AsyncStream<String>.makeStream()
    func transcribe(fileURL: URL) async -> Result<String, TranscriptionFailure> {
      begin.yield()
      var iterator = answers.makeAsyncIterator()
      return .success(await iterator.next() ?? "")
    }
  }

  @Test func aTranscriptionThatArrivesAfterRedactionIsDropped() async {
    let repository = FakeTimelineRepository()
    let room = room(repository: repository)
    let transcriber = GatedTranscriber()
    room.transcriber = transcriber
    let task = Task { await room.start() }
    await waitUntil { repository.calls.contains(.open) }
    let voice = TimelineMessage(
      eventId: "$2", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .audio(caption: nil), media: MediaReference(source: "s", mimeType: "audio/mp4"))
    await publish([voice], to: repository, in: room)
    let transcription = Task { await room.transcribe(voice) }
    var started = transcriber.started.makeAsyncIterator()
    await started.next()
    let gone = TimelineMessage(
      eventId: "$2", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .redacted)
    await publish([gone], to: repository, in: room)
    transcriber.answer.yield("Noon")
    await transcription.value
    #expect(room.transcription(of: voice) == nil)

    repository.finish()
    await task.value
  }
}
