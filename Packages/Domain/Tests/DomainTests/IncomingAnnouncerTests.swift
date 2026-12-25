import Foundation
import Testing

@testable import Domain

private final class SteppedClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let lock = NSLock()
  private var current = Instant(offset: .zero)
  private var sleepers: [(deadline: Instant, continuation: CheckedContinuation<Void, Never>)] = []

  var now: Instant { lock.withLock { current } }
  var minimumResolution: Duration { .zero }
  var date: Date {
    Date(timeIntervalSince1970: 1_000_000 + TimeInterval(now.offset.components.seconds))
  }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    await withCheckedContinuation { continuation in
      lock.withLock { sleepers.append((deadline, continuation)) }
    }
    try Task.checkCancellation()
  }

  func advance(seconds: Int) async {
    for _ in 0..<seconds {
      await settle()
      let due = lock.withLock {
        current = current.advanced(by: .seconds(1))
        let due = sleepers.filter { $0.deadline <= current }
        sleepers.removeAll { $0.deadline <= current }
        return due
      }
      for sleeper in due { sleeper.continuation.resume() }
    }
    await settle()
  }

  private func settle() async {
    try? await Task.sleep(for: .milliseconds(5))
  }
}

@MainActor
private final class Listener {
  var spoken: [IncomingAnnouncement] = []
  var canSpeak = true
}

@MainActor
struct IncomingAnnouncerTests {
  private let clock = SteppedClock()
  private let listener = Listener()

  private func announcer() -> IncomingAnnouncer {
    let clock = clock
    let listener = listener
    return IncomingAnnouncer(
      clock: clock, now: { clock.date }, canSpeak: { listener.canSpeak },
      speak: { listener.spoken.append($0) })
  }

  private func message(
    _ id: String, at seconds: TimeInterval = 0, own: Bool = false,
    body: TimelineMessage.Body = .text("Hi")
  ) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: own ? "@me:x" : "@bob:x", senderName: own ? "Me" : "Bob",
          isOwn: own, date: Date(timeIntervalSince1970: 1000 + seconds), body: body)))
  }

  private func spokenIds() -> [String] {
    listener.spoken.map {
      switch $0 {
      case .message(let message): message.eventId ?? ""
      case .several(let count): "\(count)"
      }
    }
  }

  @Test func whatIsThereWhenTheChatOpensIsNotAnnounced() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }

  @Test func aNewIncomingMessageIsAnnouncedOnce() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    let next = [message("$1"), message("$2", at: 1)]
    announcer.observe(next, isLive: true)
    announcer.observe(next, isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == ["$2"])
  }

  @Test func ownMessagesAreNotAnnounced() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    announcer.observe([message("$1"), message("$2", at: 1, own: true)], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }

  @Test func aBurstGivesOneSummary() async {
    let announcer = announcer()
    announcer.observe([message("$0")], isLive: true)
    var items = [message("$0")]
    for index in 1...5 {
      items.append(message("$\(index)", at: TimeInterval(index)))
      announcer.observe(items, isLive: true)
    }
    await clock.advance(seconds: 10)
    #expect(spokenIds() == ["5"])
  }

  @Test func messagesRightAfterAnAnnouncementWaitAndComeTogether() async {
    let announcer = announcer()
    announcer.observe([message("$0")], isLive: true)
    var items = [message("$0"), message("$1", at: 1)]
    announcer.observe(items, isLive: true)
    await clock.advance(seconds: 1)
    #expect(spokenIds() == ["$1"])
    for index in 2...3 {
      items.append(message("$\(index)", at: TimeInterval(index)))
      announcer.observe(items, isLive: true)
      await clock.advance(seconds: 1)
    }
    #expect(spokenIds() == ["$1"])
    await clock.advance(seconds: 5)
    #expect(spokenIds() == ["$1", "2"])
  }

  @Test func olderHistoryIsNotAnnounced() async {
    let announcer = announcer()
    announcer.observe([message("$5", at: 5)], isLive: true)
    announcer.observe(
      [message("$3", at: 3), message("$4", at: 4), message("$5", at: 5)], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }

  @Test func aTimelineAwayFromTheLiveEndIsSilentAndSoIsTheReturn() async {
    let announcer = announcer()
    announcer.observe([message("$9", at: 9)], isLive: true)
    announcer.observe([message("$1", at: 1), message("$2", at: 2)], isLive: false)
    announcer.observe([message("$9", at: 9), message("$10", at: 10)], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }

  @Test func anUndecryptedMessageIsAnnouncedOnceWhenItDecrypts() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    let locked = message("$2", at: 1, body: .unableToDecrypt(.unknown))
    announcer.observe([message("$1"), locked], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
    let open = [message("$1"), message("$2", at: 1)]
    announcer.observe(open, isLive: true)
    announcer.observe(open, isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == ["$2"])
  }

  @Test func undecryptedHistoryStaysSilentWhenItDecrypts() async {
    let announcer = announcer()
    announcer.observe([message("$1", body: .unableToDecrypt(.unknown))], isLive: true)
    announcer.observe([message("$1")], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }

  @Test func nothingIsSaidWhileTheGateIsShutAndNothingIsKeptForLater() async {
    let announcer = announcer()
    listener.canSpeak = false
    announcer.observe([message("$1")], isLive: true)
    announcer.observe([message("$1"), message("$2", at: 1)], isLive: true)
    await clock.advance(seconds: 5)
    listener.canSpeak = true
    await clock.advance(seconds: 5)
    #expect(spokenIds() == [])
  }

  @Test func messagesThatComeWhileTheUserTypesAreSummedUpOnceTheyStop() async {
    let announcer = announcer()
    var items = [message("$1")]
    announcer.observe(items, isLive: true)
    for index in 2...3 {
      announcer.userTyped()
      items.append(message("$\(index)", at: TimeInterval(index)))
      announcer.observe(items, isLive: true)
      await clock.advance(seconds: 3)
    }
    #expect(spokenIds() == [])
    await clock.advance(seconds: 5)
    #expect(spokenIds() == ["2"])
  }

  @Test func sendingEndsTheTypingSoTheAnswerIsSaidAtOnce() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    announcer.userTyped()
    announcer.messageSent()
    announcer.observe([message("$1"), message("$2", at: 2)], isLive: true)
    await clock.advance(seconds: 1)
    #expect(spokenIds() == ["$2"])
  }

  @Test func aMessageDeletedBeforeItIsSaidIsLeftOut() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    announcer.observe([message("$1"), message("$2", at: 1)], isLive: true)
    announcer.observe([message("$1"), message("$2", at: 1, body: .redacted)], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }

  @Test func theFirstMessageOfAnEmptyChatIsAnnounced() async {
    let announcer = announcer()
    announcer.observe([], isLive: true)
    announcer.observe([message("$1", at: 2_000_000)], isLive: true)
    await clock.advance(seconds: 10)
    #expect(spokenIds() == ["$1"])
  }

  @Test func aStoppedAnnouncerSaysNothing() async {
    let announcer = announcer()
    announcer.observe([message("$1")], isLive: true)
    announcer.observe([message("$1"), message("$2", at: 1)], isLive: true)
    announcer.stop()
    await clock.advance(seconds: 10)
    #expect(spokenIds() == [])
  }
}
