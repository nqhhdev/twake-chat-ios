import Domain
import Testing

@testable import MatrixData

struct RoomListOutputTests {
  private let room = "!a:example.org"

  private func collected<T: Sendable>(_ stream: AsyncStream<T>) async -> [T] {
    var values: [T] = []
    for await value in stream { values.append(value) }
    return values
  }

  @Test func typingIsPublishedWithoutTheRoomList() async {
    let (rooms, roomsContinuation) = AsyncStream<[RoomSummary]>.makeStream()
    let (typing, typingContinuation) = AsyncStream<[String: [String]]>.makeStream()
    var output = RoomListOutput(rooms: roomsContinuation, typing: typingContinuation)
    var rows = TypingRows()
    rows.start(room)

    rows.apply(["Alice"], in: room)
    output.publish(typing: rows)
    output.publish(typing: rows)
    rows.apply([], in: room)
    output.publish(typing: rows)
    output.finish()

    #expect(await collected(typing) == [[room: ["Alice"]], [:]])
    #expect(await collected(rooms).isEmpty)
  }

  @Test func aDroppedRoomStopsBeingShownAsTyping() async {
    let (_, roomsContinuation) = AsyncStream<[RoomSummary]>.makeStream()
    let (typing, typingContinuation) = AsyncStream<[String: [String]]>.makeStream()
    var output = RoomListOutput(rooms: roomsContinuation, typing: typingContinuation)
    var rows = TypingRows()
    rows.start(room)
    rows.apply(["Alice"], in: room)
    output.publish(typing: rows)

    rows.drop(room)
    output.publish(typing: rows)
    output.finish()

    #expect(await collected(typing) == [[room: ["Alice"]], [:]])
  }

  @Test func noRoomListIsPublishedBeforeTheFirstEntries() async {
    let (rooms, roomsContinuation) = AsyncStream<[RoomSummary]>.makeStream()
    let (_, typingContinuation) = AsyncStream<[String: [String]]>.makeStream()
    var output = RoomListOutput(rooms: roomsContinuation, typing: typingContinuation)

    output.publish(rooms: [])
    output.receivedEntries()
    output.publish(rooms: [])
    output.finish()

    #expect(await collected(rooms) == [[]])
  }
}
