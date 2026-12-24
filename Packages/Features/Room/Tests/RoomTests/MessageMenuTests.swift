import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct MessageMenuTests {
  private func message(
    eventId: String? = "$1", own: Bool = true, body: TimelineMessage.Body = .text("Hi"),
    sendState: TimelineMessage.SendState = .sent, transactionId: String? = nil,
    sendFailure: SendFailure? = nil
  ) -> TimelineMessage {
    TimelineMessage(
      eventId: eventId, senderId: own ? "@me:example.org" : "@bob:example.org",
      senderName: own ? "Me" : "Bob", isOwn: own, date: Date(timeIntervalSince1970: 0), body: body,
      sendState: sendState, transactionId: transactionId, sendFailure: sendFailure)
  }

  private func viewModel(
    repository: FakeTimelineRepository = FakeTimelineRepository(),
    details: FakeRoomDetailsRepository? = nil, archived: Bool = false
  ) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository(),
      details: details, isArchived: archived)
  }

  private func actions(_ message: TimelineMessage, in room: RoomViewModel) -> [MessageActionKind] {
    MessageActionPages.make(room.actionContext(for: message, media: [message])).flatMap { $0 }
  }

  @Test func aRoomWhereTheUserCannotPostOffersNoReplyAndNoEdit() async {
    let details = FakeRoomDetailsRepository()
    details.detailsResult = .success(
      RoomDetails(
        id: "!r", name: "News", topic: nil, alias: nil, isDirect: false, isEncrypted: false,
        isPublic: true, joinedMemberCount: 40, canSendMessages: false))
    let room = viewModel(details: details)
    await room.loadRoomState()
    let kinds = actions(message(), in: room)
    #expect(!kinds.contains(.reply))
    #expect(!kinds.contains(.edit))
    #expect(kinds.contains(.forward))
    #expect(kinds.contains(.delete))
  }

  @Test func aLeftRoomOffersNothingThatWritesToIt() {
    let kinds = actions(message(), in: viewModel(archived: true))
    for kind: MessageActionKind in [.reply, .edit, .pin, .delete] {
      #expect(!kinds.contains(kind))
    }
    #expect(kinds.contains(.copy))
  }

  @Test func aRedactedOrUndecryptedMessageCannotBeForwardedOrCopied() {
    let room = viewModel()
    for body: TimelineMessage.Body in [.redacted, .unableToDecrypt(.unknown)] {
      let kinds = actions(message(body: body), in: room)
      #expect(!kinds.contains(.forward))
      #expect(!kinds.contains(.copy))
      #expect(!kinds.contains(.edit))
    }
  }

  @Test func aStickerHasNoTextActions() {
    let kinds = actions(message(body: .sticker("cat")), in: viewModel())
    #expect(kinds.contains(.forward))
    #expect(!kinds.contains(.copy))
    #expect(!kinds.contains(.edit))
  }

  @Test func aFailedMessageOffersItsReasonCopyAndDelete() {
    let failed = message(
      eventId: nil, sendState: .failed(isRecoverable: false), transactionId: "t1",
      sendFailure: .verifyThisDevice)
    #expect(actions(failed, in: viewModel()) == [.sendFailure, .copy, .selectText, .delete])
  }

  @Test func aRoomWhereTheUserCannotPinOffersNoPin() async {
    let details = FakeRoomDetailsRepository()
    details.detailsResult = .success(
      RoomDetails(
        id: "!r", name: "News", topic: nil, alias: nil, isDirect: false, isEncrypted: false,
        isPublic: true, joinedMemberCount: 40, canPin: false))
    let room = viewModel(details: details)
    await room.loadRoomState()
    let kinds = actions(message(), in: room)
    #expect(!kinds.contains(.pin))
    #expect(kinds.contains(.reply))
  }

  @Test func aRedactedPictureLeavesTheAlbumOfAnOpenMenu() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    let first = message(body: .image(caption: nil))
    let second = message(eventId: "$2", body: .image(caption: nil))
    let album = AlbumRowModel(
      id: "a", messages: [first, second], position: .init(isFirst: true, isLast: true))
    let items = [
      TimelineItem(id: "$1", kind: .message(first)),
      TimelineItem(id: "$2", kind: .message(message(eventId: "$2", body: .redacted))),
    ]
    repository.publish(items)
    while room.state != .loaded(items) { await Task.yield() }

    #expect(room.presentAlbum(album)?.messages == [first])
    #expect(room.presentMedia(of: first, album: album) == [first])
    #expect(room.presentMedia(of: second, album: nil).isEmpty)

    repository.finish()
    await task.value
  }

  @Test func aMenuOpenedBeforeARedactionFollowsIt() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)
    let task = Task { await room.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    let original = message()
    let items = [TimelineItem(id: "$1", kind: .message(message(body: .redacted)))]
    repository.publish(items)
    while room.state != .loaded(items) { await Task.yield() }

    let present = room.presentMessage(original)
    #expect(present.body == .redacted)
    #expect(!actions(present, in: room).contains(.copy))

    repository.finish()
    await task.value
  }
}
