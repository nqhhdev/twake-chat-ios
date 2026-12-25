import Domain
import Foundation
import Testing

@testable import MatrixData

struct ActivitySharingStoreTests {
  private static let on = #"{"share_read_receipts_and_typing":true}"#
  private static let off = #"{"share_read_receipts_and_typing":false}"#

  private let file = FileManager.default.temporaryDirectory
    .appending(path: "activity-sharing-\(UUID().uuidString).json")

  private func store(_ account: Account) -> ActivitySharingStore {
    ActivitySharingStore(file: file, access: account)
  }

  @Test func anAccountThatNeverChoseSharesAsBefore() async throws {
    let account = Account(server: .missing)
    let room = Sent()

    try await store(account).markRead(room)
    await store(account).setTyping(true, in: room)

    #expect(room.sent == [.read(publicly: true), .typing(true)])
  }

  @Test func sharingOffSendsAPrivateReceiptAndNoTyping() async throws {
    let account = Account(server: .content(Self.off))
    let room = Sent()

    try await store(account).markRead(room)
    await store(account).setTyping(true, in: room)

    #expect(room.sent == [.read(publicly: false), .typing(false)])
  }

  @Test func aChoiceThatCannotBeLoadedSendsNothingPublic() async throws {
    let room = Sent()

    try await store(Account(server: .unavailable)).markRead(room)

    #expect(room.sent == [.read(publicly: false)])
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
  }

  @Test func theChoiceIsReadByANewSession() async throws {
    try await store(Account(server: .missing)).set(false)

    #expect(await store(Account(server: .unavailable)).shares() == false)
  }

  @Test func aSyncedCopyFromBeforeTheChoiceDoesNotTurnSharingBackOn() async throws {
    let account = Account(server: .content(Self.on), stored: Self.on)
    try await store(account).set(false)

    #expect(await store(account).shares() == false)
  }

  @Test func anotherDevicesChoiceArrivesBySync() async {
    let account = Account(server: .missing)
    #expect(await store(account).shares() == true)
    account.stored = Self.off

    #expect(await store(account).shares() == false)
  }

  @Test func aFailedWriteKeepsTheOldChoice() async {
    let account = Account(server: .missing, refusesWrites: true)

    await #expect(throws: (any Error).self) { try await store(account).set(false) }

    #expect(await store(account).shares() == true)
  }

  private final class Account: AccountDataAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var server: AccountDataRead
    private var synced: String?
    private let refusesWrites: Bool

    init(server: AccountDataRead, stored: String? = nil, refusesWrites: Bool = false) {
      self.server = server
      synced = stored
      self.refusesWrites = refusesWrites
    }

    var stored: String? {
      get { lock.withLock { synced } }
      set { lock.withLock { synced = newValue } }
    }

    func storedAccountData(eventType: String) async -> String? { stored }

    func serverAccountData(eventType: String) async -> AccountDataRead {
      lock.withLock { server }
    }

    func setAccountData(eventType: String, content: String) async throws {
      guard !refusesWrites else { throw AccountDataError.notSignedIn }
      lock.withLock { server = .content(content) }
    }
  }

  private final class Sent: ActivityRoom, @unchecked Sendable {
    enum Event: Equatable {
      case read(publicly: Bool)
      case typing(Bool)
    }

    private let lock = NSLock()
    private var events: [Event] = []

    var sent: [Event] { lock.withLock { events } }

    func markRead(publicly: Bool) async throws {
      lock.withLock { events.append(.read(publicly: publicly)) }
    }

    func typingNotice(isTyping: Bool) async throws {
      lock.withLock { events.append(.typing(isTyping)) }
    }
  }
}
