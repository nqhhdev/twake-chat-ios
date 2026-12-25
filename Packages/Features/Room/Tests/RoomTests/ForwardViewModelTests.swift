import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct ForwardViewModelTests {
  private func text(_ id: String) -> TimelineMessage {
    TimelineMessage(
      eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 1_700_000_000), body: .text("hi"))
  }

  private func chat(_ id: String, isSpace: Bool = false) -> RoomSummary {
    RoomSummary(
      id: id, name: id, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      isSpace: isSpace)
  }

  private func room(targets: [RoomSummary] = []) -> (RoomViewModel, FakeTimelineRepository) {
    let timeline = FakeTimelineRepository()
    let room = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: timeline, media: FakeMediaRepository(),
      forwardTargets: { targets })
    return (room, timeline)
  }

  private func forward(
    _ ids: [String], to chats: [String], from room: RoomViewModel
  ) -> ForwardViewModel {
    let forward = ForwardViewModel(messages: ids.map { text($0) }, room: room)
    for id in chats { forward.toggle(chat(id)) }
    return forward
  }

  @Test func eachChatGetsEveryMessageOneAfterAnother() async {
    let (room, timeline) = room()
    let forward = forward(["$1", "$2"], to: ["!a", "!b", "!c"], from: room)
    await forward.send()
    #expect(
      timeline.calls == [
        .forward("$1", "!a"), .forward("$2", "!a"), .forward("$1", "!b"),
        .forward("$2", "!b"), .forward("$1", "!c"), .forward("$2", "!c"),
      ])
    #expect(forward.isComplete)
    #expect(room.errorMessage == nil)
  }

  @Test func oneFailingChatIsNamedAndTheOthersStillGetTheMessages() async {
    let (room, timeline) = room()
    timeline.forwardFailures = ["!b": .forbidden]
    let forward = forward(["$1", "$2"], to: ["!a", "!b", "!c"], from: room)
    await forward.send()
    #expect(
      timeline.calls == [
        .forward("$1", "!a"), .forward("$2", "!a"), .forward("$1", "!b"),
        .forward("$1", "!c"), .forward("$2", "!c"),
      ])
    #expect(
      forward.summary(of: chat("!b"))
        == "2 messages could not be forwarded. You are not allowed to post in this chat.")
    #expect(forward.summary(of: chat("!a")) == "Sent")
    #expect(room.errorMessage == "Not everything was forwarded to !b.")
  }

  @Test func tryingAgainSendsOnlyToTheChatThatFailed() async {
    let (room, timeline) = room()
    timeline.forwardFailures = ["!b": .network]
    let forward = forward(["$1", "$2"], to: ["!a", "!b"], from: room)
    await forward.send()
    #expect(forward.canRetry)
    let before = timeline.calls.count
    timeline.forwardFailures = [:]
    await forward.send()
    #expect(
      Array(timeline.calls.dropFirst(before)) == [.forward("$1", "!b"), .forward("$2", "!b")])
    #expect(forward.isComplete)
    #expect(room.errorMessage == nil)
  }

  @Test func aChatThatMustBeEncryptedIsRefusedWithTheReason() async {
    let (room, timeline) = room()
    timeline.forwardFailures = ["!plain": .notEncrypted]
    let forward = forward(["$1"], to: ["!plain", "!b"], from: room)
    await forward.send()
    #expect(timeline.calls.last == .forward("$1", "!b"))
    #expect(forward.summary(of: chat("!plain")).contains(RoomViewModel.notEncryptedRefusal))
    #expect(forward.summary(of: chat("!b")) == "Sent")
  }

  @Test func noMoreThanTheLimitCanBeChosen() {
    let (room, _) = room()
    let ids = (0...ForwardViewModel.limit).map { "!\($0)" }
    let forward = forward(["$1"], to: ids, from: room)
    #expect(forward.selected.count == ForwardViewModel.limit)
    #expect(forward.isFull)
    forward.toggle(chat("!0"))
    #expect(!forward.isFull)
  }

  @Test func aSpaceIsNotOffered() {
    let (room, _) = room(targets: [chat("!a"), chat("!space", isSpace: true)])
    #expect(ForwardViewModel(messages: [], room: room).targets.map(\.id) == ["!a"])
  }

  @Test func aMessageDeletedMeanwhileIsNotSent() async {
    let (room, timeline) = room()
    let task = Task { await room.start() }
    while !timeline.calls.contains(.open) { await Task.yield() }
    let deleted = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 1_700_000_000), body: .redacted)
    let items = [TimelineItem(id: "1", kind: .message(deleted))]
    timeline.publish(items)
    while room.state != .loaded(items) { await Task.yield() }
    let forward = forward(["$1", "$2"], to: ["!a"], from: room)
    await forward.send()
    #expect(timeline.calls.filter { $0 == .forward("$1", "!a") }.isEmpty)
    #expect(timeline.calls.contains(.forward("$2", "!a")))
    #expect(forward.summary(of: chat("!a")) == "1 deleted message was not forwarded.")
    timeline.finish()
    await task.value
  }

  @Test func anUndecryptedMessageIsLeftOutAndSaid() async {
    let (room, timeline) = room()
    let locked = TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 1_700_000_000), body: .unableToDecrypt(.unknown))
    #expect(!RoomViewModel.canForward(locked))
    #expect(RoomViewModel.canForward(text("$2")))
    let forward = ForwardViewModel(messages: [locked, text("$2")], room: room)
    forward.toggle(chat("!a"))
    await forward.send()
    #expect(timeline.calls == [.forward("$2", "!a")])
    #expect(
      forward.summary(of: chat("!a"))
        == "1 message could not be decrypted and was not forwarded.")
    #expect(!forward.canRetry)
  }

  @Test func theRoomHoldsTheSendUntilTheForwardIsDone() async {
    let (room, timeline) = room()
    let forward = forward(["$1"], to: ["!a"], from: room)
    await forward.send()
    #expect(timeline.heldSends == 0)
    #expect(room.sendsInFlight == 0)
  }
}
