import Domain
import Foundation
import Testing

@testable import MatrixData

struct TimelineReadTests {
  @Test func aFlaggedUnreadRoomClearsTheFlagWhenRead() async {
    let room = ReadRoom(flagged: true)
    await TimelineRead.acknowledge(room, policy: ReceiptPolicy(sharesActivity: true))
    #expect(room.receipts == [.read, .fullyRead])
    #expect(room.cleared)
  }

  @Test func aRoomThatIsNotFlaggedDoesNotClearTheFlag() async {
    let room = ReadRoom(flagged: false)
    await TimelineRead.acknowledge(room, policy: ReceiptPolicy(sharesActivity: true))
    #expect(room.receipts == [.read, .fullyRead])
    #expect(!room.cleared)
  }

  @Test func aRoomReadWithSharingOffGetsAPrivateReceipt() async {
    let room = ReadRoom(flagged: false)
    await TimelineRead.acknowledge(room, policy: ReceiptPolicy(sharesActivity: false))
    #expect(room.receipts == [.readPrivate, .fullyRead])
  }
}

private final class ReadRoom: TimelineReadTarget, @unchecked Sendable {
  private let lock = NSLock()
  private var _receipts: [TimelineRead.Receipt] = []
  private var _cleared = false
  let flagged: Bool

  init(flagged: Bool) { self.flagged = flagged }

  var receipts: [TimelineRead.Receipt] { lock.withLock { _receipts } }
  var cleared: Bool { lock.withLock { _cleared } }

  func send(_ receipt: TimelineRead.Receipt) async {
    lock.withLock { _receipts.append(receipt) }
  }

  func isMarkedUnread() async -> Bool { flagged }

  func clearUnreadFlag() async {
    lock.withLock { _cleared = true }
  }
}
