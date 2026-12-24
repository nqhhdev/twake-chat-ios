import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct TranslationTests {
  private func message(
    own: Bool = false, body: TimelineMessage.Body = .text("Bonjour"),
    reactions: [TimelineMessage.Reaction] = []
  ) -> TimelineMessage {
    TimelineMessage(
      eventId: "$1", senderId: own ? "@me:example.org" : "@bob:example.org",
      senderName: own ? "Me" : "Bob", isOwn: own, date: Date(timeIntervalSince1970: 0), body: body,
      reactions: reactions)
  }

  private func viewModel(repository: FakeTimelineRepository = FakeTimelineRepository())
    -> RoomViewModel
  {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
  }

  @Test func onlySomeoneElsesTextCanBeTranslated() {
    let room = viewModel()
    #expect(room.canTranslate(message()))
    #expect(!room.canTranslate(message(own: true)))
    #expect(!room.canTranslate(message(body: .image(caption: "x"))))
    #expect(!room.canTranslate(message(body: .text("   "))))
  }

  @Test func theTranslationReplacesTheTextUntilTheOriginalIsShown() {
    let room = viewModel()
    let bonjour = message()
    room.translate(bonjour)
    #expect(room.translation(of: bonjour) == .translating)
    #expect(!room.canTranslate(bonjour))
    room.finishTranslation(of: "$1", text: " Hello ")
    #expect(room.translation(of: bonjour) == .translated("Hello"))
    room.showOriginal(bonjour)
    #expect(room.translation(of: bonjour) == nil)
    #expect(room.canTranslate(bonjour))
  }

  @Test func aFailedTranslationSaysSoAndKeepsTheOriginal() {
    let room = viewModel()
    let bonjour = message()
    room.translate(bonjour)
    room.finishTranslation(of: "$1", text: nil)
    #expect(room.translation(of: bonjour) == nil)
    #expect(room.errorMessage == "Could not translate this message.")
  }

  @Test func aLateAnswerAfterShowingTheOriginalIsIgnored() {
    let room = viewModel()
    let bonjour = message()
    room.translate(bonjour)
    room.showOriginal(bonjour)
    room.finishTranslation(of: "$1", text: "Hello")
    #expect(room.translation(of: bonjour) == nil)
  }

  @Test func theFormattedTextIsWhatIsTranslated() {
    var formatted = AttributedString("Bonjour ")
    formatted += AttributedString("Bob")
    let rich = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("Bonjour [Bob](https://matrix.to/#/@bob:example.org)"), formatted: formatted)
    #expect(RoomViewModel.translationSource(of: rich) == "Bonjour Bob")
  }

  @Test func anEditDropsTheTranslationOfTheOldText() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    let bonjour = message()
    await publish(bonjour, to: repository, in: room)
    room.translate(bonjour)
    room.finishTranslation(of: "$1", text: "Hello")

    let reacted = message(reactions: [.init(key: "👍", count: 1, includesOwn: false)])
    await publish(reacted, to: repository, in: room)
    #expect(room.translation(of: reacted) == .translated("Hello"))

    let edited = message(body: .text("Bonsoir"))
    await publish(edited, to: repository, in: room)
    #expect(room.translation(of: edited) == nil)
    #expect(room.canTranslate(edited))

    repository.finish()
    await task.value
  }

  @Test func anEditDropsATranslationStillInFlight() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    let bonjour = message()
    await publish(bonjour, to: repository, in: room)
    room.translate(bonjour)

    let edited = message(body: .text("Bonsoir"))
    await publish(edited, to: repository, in: room)
    #expect(room.translation(of: edited) == nil)
    room.finishTranslation(of: "$1", text: "Hello")
    #expect(room.translation(of: edited) == nil)

    repository.finish()
    await task.value
  }

  @Test func aLateAnswerForTheOldTextDoesNotAnswerTheNewRequest() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    let bonjour = message()
    await publish(bonjour, to: repository, in: room)
    room.translate(bonjour)

    let edited = message(body: .text("Bonsoir"))
    await publish(edited, to: repository, in: room)
    room.translate(edited)
    room.finishTranslation(of: "$1", text: "Hello", source: "Bonjour")
    #expect(room.translation(of: edited) == .translating)
    room.finishTranslation(of: "$1", text: "Good evening", source: "Bonsoir")
    #expect(room.translation(of: edited) == .translated("Good evening"))

    repository.finish()
    await task.value
  }

  @Test func translatingFromAMenuOpenedBeforeAnEditTranslatesThePresentText() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    await waitUntil { repository.calls.contains(.open) }
    let bonjour = message()
    await publish(bonjour, to: repository, in: room)
    let edited = message(body: .text("Bonsoir"))
    await publish(edited, to: repository, in: room)

    room.translate(bonjour)
    #expect(room.translation(of: edited) == .translating)
    room.finishTranslation(of: "$1", text: "Good evening", source: "Bonsoir")
    #expect(room.translation(of: edited) == .translated("Good evening"))

    repository.finish()
    await task.value
  }

  @Test func translatingFromAMenuOpenedBeforeARedactionStartsNothing() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    await waitUntil { repository.calls.contains(.open) }
    let bonjour = message()
    await publish(bonjour, to: repository, in: room)
    let redacted = message(body: .redacted)
    await publish(redacted, to: repository, in: room)

    room.translate(bonjour)
    #expect(room.translation(of: redacted) == nil)

    repository.finish()
    await task.value
  }

  private func publish(
    _ message: TimelineMessage, to repository: FakeTimelineRepository, in room: RoomViewModel
  ) async {
    let items = [TimelineItem(id: "$1", kind: .message(message))]
    repository.publish(items)
    while room.state != .loaded(items) { await Task.yield() }
  }
}
