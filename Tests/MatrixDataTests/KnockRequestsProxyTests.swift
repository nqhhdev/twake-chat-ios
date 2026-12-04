import Domain
import Foundation
import Testing

@testable import MatrixData

struct KnockRequestsProxyTests {
  private final class FakeFeed: KnockFeed, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable ([KnockNotice]) -> Void)?

    func subscribe(onChange: @escaping @Sendable ([KnockNotice]) -> Void) async throws
      -> any KnockSubscription
    {
      lock.withLock { self.onChange = onChange }
      return Idle()
    }

    func emit(_ notices: [KnockNotice]) {
      lock.withLock { onChange }?(notices)
    }

    func allowsInvite() async -> Bool { true }
    func accept(id: String) async throws {}
    func decline(id: String) async throws {}
    func declineAndBan(id: String) async throws {}
    func markSeen() async {}

    private struct Idle: KnockSubscription {
      func cancel() {}
    }
  }

  private func notice(_ id: String, seen: Bool = false) -> KnockNotice {
    KnockNotice(
      eventId: id, userId: "@ada:example.org", displayName: "Ada", avatarURL: nil,
      reason: "Please", timestamp: 1_700_000_000_000, isSeen: seen)
  }

  @Test func mapsRequestsAndDropsOnesAcceptedElsewhere() async {
    let feed = FakeFeed()
    let proxy = KnockRequestsProxy { _ in feed }
    let stream = await proxy.requests(roomId: "!r:example.org")
    var iterator = stream.makeAsyncIterator()
    feed.emit([notice("$a"), notice("$b", seen: true)])
    let first = await iterator.next() ?? []
    #expect(first.map(\.id) == ["$a", "$b"])
    #expect(first.first?.displayName == "Ada")
    #expect(first.first?.reason == "Please")
    #expect(first.first?.userId == "@ada:example.org")
    #expect(first.first?.isSeen == false)
    #expect(first.last?.isSeen == true)
    #expect(first.first?.timestamp == Date(timeIntervalSince1970: 1_700_000_000))
    feed.emit([notice("$b", seen: true)])
    let second = await iterator.next() ?? []
    #expect(second.map(\.id) == ["$b"])
  }
}
