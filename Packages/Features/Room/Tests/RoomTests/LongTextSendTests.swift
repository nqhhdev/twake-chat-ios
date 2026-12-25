import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct LongTextSendTests {
  private let first = String(repeating: "a", count: 4000)
  private let second = String(repeating: "b", count: 3000)
  private let third = String(repeating: "c", count: 100)
  private var long: String { [first, second, third].joined(separator: "\n") }

  private func viewModel(
    _ repository: FakeTimelineRepository, room: String = #function
  ) -> RoomViewModel {
    RoomViewModel(
      roomId: "!\(room)", roomName: "Team", repository: repository, media: FakeMediaRepository())
  }

  private func reply(_ viewModel: RoomViewModel) {
    viewModel.composerMode = .reply(eventId: "$1", to: .init(senderName: "Bob", text: "hello"))
  }

  @Test func aLongReplyIsSentInOrderWithTheReplyOnTheFirstPart() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    reply(viewModel)
    viewModel.draft = long
    await viewModel.send()
    #expect(repository.calls == [.reply(first, "$1"), .send(second + "\n" + third)])
    #expect(viewModel.draft.isEmpty)
    #expect(repository.draft == nil)
    #expect(repository.savedDrafts == [long, second + "\n" + third, ""])
  }

  @Test func aPartThatCannotBeQueuedLeavesOnlyTheUnsentTextInTheComposer() async {
    let repository = FakeTimelineRepository()
    repository.failTexts([.success(()), .failure(.requestFailed)])
    let viewModel = viewModel(repository)
    viewModel.draft = long
    await viewModel.send()
    #expect(viewModel.draft == second + "\n" + third)
    #expect(repository.draft == viewModel.draft)
    #expect(viewModel.composerMode == .new)
    #expect(viewModel.errorMessage != nil)
    await viewModel.send()
    #expect(repository.calls.suffix(1) == [.send(second + "\n" + third)])
    #expect(repository.calls.count == 3)
  }

  @Test func aLongReplyWhoseFirstPartFailsStaysAReply() async {
    let repository = FakeTimelineRepository()
    repository.failTexts([.failure(.tooLarge)])
    let viewModel = viewModel(repository)
    reply(viewModel)
    viewModel.draft = long
    await viewModel.send()
    #expect(viewModel.draft == long)
    #expect(Self.isReply(viewModel.composerMode))
    #expect(viewModel.errorMessage == "Too long to send")
    #expect(repository.calls == [.reply(first, "$1")])
  }

  private static func isReply(_ mode: RoomViewModel.ComposerMode) -> Bool {
    if case .reply = mode { true } else { false }
  }

  @Test func aMessageSentMeanwhileWaitsForEveryPart() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    let other = self.viewModel(repository)
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let firstPart = first
    repository.beforeTextSent = { text in
      if text == firstPart { for await _ in gate {} }
    }
    viewModel.draft = long
    let sending = Task { await viewModel.send() }
    while !repository.calls.contains(.send(first)) { await Task.yield() }
    other.draft = "quick"
    let quick = Task { await other.send() }
    while !other.draft.isEmpty { await Task.yield() }
    open.finish()
    await sending.value
    await quick.value
    #expect(
      repository.calls.filter { if case .send = $0 { true } else { false } }
        == [.send(first), .send(second + "\n" + third), .send("quick")])
  }

  @Test(arguments: [true, false])
  func leavingTheChatWaitsForAMessageStillInTheQueue(_ sends: Bool) async {
    let repository = FakeTimelineRepository()
    if !sends { repository.failTexts([.success(()), .success(()), .failure(.requestFailed)]) }
    let viewModel = viewModel(repository, room: "leave\(sends)")
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let firstPart = first
    repository.beforeTextSent = { text in
      if text == firstPart { for await _ in gate {} }
    }
    let screen = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    viewModel.draft = long
    let sending = Task { await viewModel.send() }
    while !repository.calls.contains(.send(first)) { await Task.yield() }
    viewModel.draft = "quick"
    let quick = Task { await viewModel.send() }
    while !viewModel.draft.isEmpty { await Task.yield() }
    repository.finish()
    for _ in 0..<50 { await Task.yield() }
    #expect(!repository.calls.contains(.close))
    open.finish()
    await sending.value
    await quick.value
    await screen.value
    #expect(repository.calls.contains(.send("quick")))
    #expect(repository.draft == (sends ? nil : "quick"))
  }

  @Test func aShortMessageStillStoppingTypingIsNotOvertakenOrLost() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    viewModel.typingClock = ManualTypingClock()
    let screen = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    viewModel.draft = "quick"
    await viewModel.draftDidChange(from: "", to: "quick")
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let (reached, reach) = AsyncStream.makeStream(of: Void.self)
    repository.beforeTyping = {
      reach.finish()
      for await _ in gate {}
    }
    let quick = Task { await viewModel.send() }
    for await _ in reached {}
    viewModel.draft = long
    let sending = Task { await viewModel.send() }
    while !viewModel.draft.isEmpty { await Task.yield() }
    repository.finish()
    for _ in 0..<50 { await Task.yield() }
    #expect(!repository.calls.contains(.close))
    open.finish()
    await quick.value
    await sending.value
    await screen.value
    #expect(
      repository.calls.filter { if case .send = $0 { true } else { false } }
        == [.send("quick"), .send(first), .send(second + "\n" + third)])
  }

  @Test func theUnsentTextDoesNotReplaceAnOpenEdit() async {
    let repository = FakeTimelineRepository()
    repository.failTexts([.success(()), .failure(.requestFailed)])
    let viewModel = viewModel(repository)
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let firstPart = first
    repository.beforeTextSent = { text in
      if text == firstPart { for await _ in gate {} }
    }
    viewModel.draft = long
    let sending = Task { await viewModel.send() }
    while !repository.calls.contains(.send(first)) { await Task.yield() }
    viewModel.composerMode = .edit(eventId: "$1")
    viewModel.draft = "edited"
    open.finish()
    await sending.value
    #expect(viewModel.draft == "edited")
    #expect(repository.draft == second + "\n" + third)
    viewModel.cancelComposerMode()
    #expect(viewModel.draft == second + "\n" + third)
  }

  @Test func aLongEditSendsNothingAndSaysWhy() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    viewModel.composerMode = .edit(eventId: "$1")
    viewModel.draft = long
    await viewModel.send()
    #expect(repository.calls.isEmpty)
    #expect(viewModel.draft == long)
    #expect(
      viewModel.errorMessage == "This edit is too long. Shorten it or send it as a new message.")
  }

  @Test(arguments: ["/me ", "/shrug "])
  func aLongCommandIsNotSplit(_ command: String) async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    viewModel.draft = command + long
    await viewModel.send()
    #expect(repository.calls.isEmpty)
    #expect(viewModel.errorMessage == "This command is too long. Shorten it.")
  }

  @Test func theHintCountsTheMessagesALongDraftWillBecome() async {
    let viewModel = viewModel(FakeTimelineRepository())
    viewModel.draft = long
    await viewModel.updateSendHint(settle: .zero)
    #expect(viewModel.partCount == 2)
    #expect(!viewModel.offersTextFile)
    viewModel.composerMode = .edit(eventId: "$1")
    await viewModel.updateSendHint(settle: .zero)
    #expect(viewModel.partCount == 1)
  }

  @Test func aVeryLongDraftCanBeSentAsATextFile() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    viewModel.draft = String(repeating: "log line\n", count: 5000)
    await viewModel.updateSendHint(settle: .zero)
    #expect(viewModel.offersTextFile)
    await viewModel.sendDraftAsTextFile()
    #expect(viewModel.draft.isEmpty)
    guard case .attachment(let attachment) = repository.calls.last else {
      Issue.record("no file was sent")
      return
    }
    #expect(attachment.kind == .file)
    #expect(attachment.mimeType == "text/plain")
  }
}
