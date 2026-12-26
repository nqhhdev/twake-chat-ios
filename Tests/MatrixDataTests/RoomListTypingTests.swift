import Domain
import Testing

@testable import MatrixData

struct RoomListTypingTests {
  private final class Listeners {
    private(set) var publishRequests = 0
    private(set) var opened: [String] = []
    private(set) var open: Set<String> = []

    func subscribe(_ roomId: String) -> (() -> Void)? {
      opened.append(roomId)
      open.insert(roomId)
      return { self.open.remove(roomId) }
    }

    func requestPublish() {
      publishRequests += 1
    }
  }

  private func room(_ id: String, isInvite: Bool = false, isSpace: Bool = false) -> RoomSummary {
    RoomSummary(
      id: id, name: id, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      isInvite: isInvite, isSpace: isSpace)
  }

  private func typing(_ listeners: Listeners) -> RoomListTyping {
    RoomListTyping(subscribe: listeners.subscribe, requestPublish: listeners.requestPublish)
  }

  @Test func aRoomThatIsNotShownOpensNoSubscription() {
    let listeners = Listeners()
    var followed = typing(listeners)
    let rooms = (0..<200).map { room("!\($0)") }

    followed.follow(rooms, shown: [])
    #expect(listeners.opened.isEmpty)

    followed.follow(rooms, shown: ["!3", "!4"])
    #expect(listeners.open == ["!3", "!4"])
  }

  @Test func aRoomOutOfRangeIsDroppedAndOneStillShownIsKept() {
    let listeners = Listeners()
    var followed = typing(listeners)
    let rooms = [room("!a"), room("!b"), room("!c")]
    followed.follow(rooms, shown: ["!a", "!b"])
    followed.receive(["Alice"], in: "!a")
    followed.receive(["Bob"], in: "!b")

    followed.follow(rooms, shown: ["!b", "!c"])

    #expect(listeners.open == ["!b", "!c"])
    #expect(listeners.opened.filter { $0 == "!b" }.count == 1)
    #expect(followed.takeRows().typing == ["!b": ["Bob"]])
  }

  @Test func aShownRoomIsFollowedOnceItArrivesInTheList() {
    let listeners = Listeners()
    var followed = typing(listeners)

    followed.follow([], shown: ["!a"])
    followed.follow([room("!a")], shown: ["!a"])

    #expect(listeners.open == ["!a"])
  }

  @Test func invitesAndSpacesAreNotFollowed() {
    let listeners = Listeners()
    var followed = typing(listeners)

    followed.follow(
      [room("!invite", isInvite: true), room("!space", isSpace: true)],
      shown: ["!invite", "!space"])

    #expect(listeners.opened.isEmpty)
  }

  @Test func aBurstOfTypingAsksForOnePublish() {
    let listeners = Listeners()
    var followed = typing(listeners)
    followed.follow([room("!a"), room("!b")], shown: ["!a", "!b"])

    followed.receive(["Alice"], in: "!a")
    followed.receive(["Bob"], in: "!b")
    followed.receive(["Alice", "Carol"], in: "!a")
    #expect(listeners.publishRequests == 1)
    #expect(followed.takeRows().typing == ["!a": ["Alice", "Carol"], "!b": ["Bob"]])

    followed.receive([], in: "!a")
    #expect(listeners.publishRequests == 2)
  }

  @Test func stoppingClosesEverySubscription() {
    let listeners = Listeners()
    var followed = typing(listeners)
    followed.follow([room("!a"), room("!b")], shown: ["!a", "!b"])

    followed.stopAll()

    #expect(listeners.open.isEmpty)
    #expect(followed.takeRows().typing.isEmpty)
  }
}
