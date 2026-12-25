import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomLiveStateTests {
  private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
      guard !isOpen else { return }
      await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
      isOpen = true
      for continuation in waiting { continuation.resume() }
      waiting = []
    }
  }

  private final class Capture: VoiceCapture {
    let url: URL
    let currentTime: TimeInterval = 5
    init(url: URL) { self.url = url }
    func record() -> Bool { true }
    func stop() {}
    func updateMeters() {}
    func averagePower(forChannel channelNumber: Int) -> Float { 0 }
  }

  private let timeline = FakeTimelineRepository()
  private let details = FakeRoomDetailsRepository()

  private func message(_ id: String) -> TimelineMessage {
    TimelineMessage(
      eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 0), body: .text("hi"))
  }

  private func room(
    name: String = "Team", canSendMessages: Bool = true, successorRoomId: String? = nil,
    canPin: Bool = true
  ) -> RoomDetails {
    RoomDetails(
      id: "!r:example.org", name: name, topic: nil, alias: nil, isDirect: false,
      isEncrypted: false, isPublic: false, joinedMemberCount: 3, successorRoomId: successorRoomId,
      canSendMessages: canSendMessages, canPin: canPin)
  }

  private func open() async -> (RoomViewModel, Task<Void, Never>) {
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: timeline,
      media: FakeMediaRepository(), details: details)
    let task = Task { await viewModel.start() }
    while !timeline.isFollowingRoom || !timeline.isFollowingPins { await Task.yield() }
    return (viewModel, task)
  }

  private func close(_ task: Task<Void, Never>) async {
    timeline.finish()
    await task.value
  }

  private func shows(_ viewModel: RoomViewModel, _ ids: [String]) async {
    while viewModel.pinned.compactMap(\.eventId) != ids { await Task.yield() }
  }

  @Test func pinsFollowAnotherPersonAndTheShownPinStaysInRange() async {
    timeline.pinned = [message("$a"), message("$b"), message("$c")]
    let (viewModel, task) = await open()
    await shows(viewModel, ["$a", "$b", "$c"])
    #expect(viewModel.currentPinned?.eventId == "$c")

    timeline.pinned = [message("$a"), message("$b")]
    await shows(viewModel, ["$a", "$b"])
    #expect(viewModel.pinnedIndex == 1)

    viewModel.showPreviousPinned()
    timeline.pinned = [message("$a"), message("$b"), message("$d")]
    await shows(viewModel, ["$a", "$b", "$d"])
    #expect(viewModel.currentPinned?.eventId == "$d")

    viewModel.showPreviousPinned()
    timeline.pinned = [message("$b"), message("$d")]
    await shows(viewModel, ["$b", "$d"])
    #expect(viewModel.currentPinned?.eventId == "$b")

    timeline.pinned = []
    await shows(viewModel, [])
    #expect(viewModel.pinnedIndex == 0)
    #expect(viewModel.currentPinned == nil)
    await close(task)
  }

  @Test func losingTheRightToSendKeepsWhatWasTypedAndTheReply() async {
    details.detailsResult = .success(room())
    let (viewModel, task) = await open()
    while viewModel.memberCount == nil { await Task.yield() }
    let reply = RoomViewModel.ComposerMode.reply(
      eventId: "$a", to: TimelineMessage.Reply(senderName: "Bob", text: "hi"))
    viewModel.composerMode = reply
    viewModel.draft = "half a sentence"

    details.detailsResult = .success(room(name: "Renamed", canSendMessages: false, canPin: false))
    timeline.changeRoom()
    while viewModel.canSendMessages { await Task.yield() }

    #expect(viewModel.draft == "half a sentence")
    #expect(viewModel.composerMode == reply)
    #expect(viewModel.roomName == "Renamed")
    #expect(!viewModel.canPin)
    await close(task)
  }

  @Test func anUpgradedRoomShowsItsSuccessor() async {
    details.detailsResult = .success(room())
    let (viewModel, task) = await open()
    while viewModel.memberCount == nil { await Task.yield() }
    #expect(viewModel.successorLink == nil)

    details.detailsResult = .success(room(successorRoomId: "!next:example.org"))
    timeline.changeRoom()
    while viewModel.successorLink == nil { await Task.yield() }
    await close(task)
  }

  @Test func manyChangesDuringOneReloadGiveOneMoreReload() async {
    let gate = Gate()
    details.detailsResult = .success(room())
    details.beforeDetails = { await gate.pass() }
    let (_, task) = await open()
    while details.detailsCalls < 1 { await Task.yield() }

    for _ in 0..<5 { timeline.changeRoom() }
    await gate.open()
    while details.detailsCalls < 2 { await Task.yield() }
    await close(task)

    #expect(details.detailsCalls == 2)
  }

  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  private func recordingVoice() async -> VoiceRecorder {
    let recorder = VoiceRecorder(requestPermission: { true }, makeCapture: Capture.init)
    recorder.holdChanged(true)
    _ = await recorder.start(
      in: folder, audio: AudioSessionCoordinator(session: FakeAudioSession(category: .ambient)))
    return recorder
  }

  private func isKept(_ viewModel: RoomViewModel) -> Bool {
    viewModel.unsentVoice.map {
      FileManager.default.fileExists(
        atPath: $0.url.deletingLastPathComponent().path(percentEncoded: false))
    } ?? false
  }

  private func loseTheRightToSend(_ viewModel: RoomViewModel) async {
    while viewModel.memberCount == nil { await Task.yield() }
    details.detailsResult = .success(room(canSendMessages: false))
    timeline.changeRoom()
    while viewModel.canSendMessages { await Task.yield() }
  }

  @Test func losingTheRightToSendKeepsTheVoiceNoteUntilTheChatIsLeft() async throws {
    details.detailsResult = .success(room())
    let (viewModel, task) = await open()
    let recorder = await recordingVoice()
    await loseTheRightToSend(viewModel)
    viewModel.stopRecording(recorder)

    #expect(!recorder.isRecording)
    #expect(viewModel.unsentVoice?.duration == 5)
    #expect(isKept(viewModel))
    #expect(timeline.voiceNotesHeld == 1)
    await viewModel.sendUnsentVoice()
    let url = try #require(viewModel.unsentVoice?.url)
    viewModel.leaveChat()
    #expect(viewModel.unsentVoice == nil)
    #expect(timeline.voiceNotesHeld == 0)
    #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    #expect(
      !FileManager.default.fileExists(
        atPath: url.deletingLastPathComponent().path(percentEncoded: false)))
    await close(task)
  }

  @Test func lettingGoOfTheMicAfterTheRightIsLostKeepsTheNoteInsteadOfSending() async {
    details.detailsResult = .success(room())
    let (viewModel, task) = await open()
    let recorder = await recordingVoice()
    await loseTheRightToSend(viewModel)

    #expect(viewModel.releaseRecording(recorder, cancelled: false)?.duration == nil)
    viewModel.stopRecording(recorder)

    #expect(isKept(viewModel))
    viewModel.discardUnsentVoice()
    #expect(viewModel.unsentVoice == nil)
    await close(task)
  }

  @Test func aClosedThreadKeepsNoVoiceNote() async {
    details.detailsResult = .success(room())
    let (viewModel, task) = await open()
    let recorder = await recordingVoice()
    await loseTheRightToSend(viewModel)

    viewModel.closeThread()
    viewModel.stopRecording(recorder)

    #expect(viewModel.unsentVoice == nil)
    #expect(timeline.voiceNotesHeld == 0)
    await close(task)
  }

  @Test func leavingTheChatDiscardsTheRecording() async {
    let (viewModel, task) = await open()
    let recorder = await recordingVoice()

    viewModel.stopRecording(recorder)

    #expect(!recorder.isRecording)
    #expect(viewModel.unsentVoice == nil)
    await close(task)
  }

  @Test func aStartOvertakenWhileOpeningLeavesTheNewSubscriptions() async {
    let gate = Gate()
    timeline.beforeOpen = { await gate.pass() }
    details.detailsResult = .success(room())
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: timeline,
      media: FakeMediaRepository(), details: details)
    let stale = Task { await viewModel.start() }
    while timeline.beforeOpen != nil { await Task.yield() }
    let current = Task { await viewModel.start() }
    while viewModel.memberCount == nil { await Task.yield() }

    await gate.open()
    await stale.value

    #expect(timeline.isFollowingRoom)
    #expect(timeline.isFollowingPins)
    details.detailsResult = .success(room(canSendMessages: false))
    timeline.changeRoom()
    while viewModel.canSendMessages { await Task.yield() }
    current.cancel()
    await current.value
  }

  @Test func closingTheChatEndsBothSubscriptions() async {
    let (_, task) = await open()
    await close(task)

    #expect(!timeline.isFollowingRoom)
    #expect(!timeline.isFollowingPins)
  }
}
