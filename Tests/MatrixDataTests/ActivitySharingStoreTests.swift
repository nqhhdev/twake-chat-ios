import Domain
import Foundation
import Testing

@testable import MatrixData

struct ActivitySharingStoreTests {
  private static let on = #"{"share_read_receipts_and_typing":true}"#
  private static let off = #"{"share_read_receipts_and_typing":false}"#

  private let file = FileManager.default.temporaryDirectory
    .appending(path: "activity-sharing-\(UUID().uuidString).json")
  private let clock = ManualClock()
  private let loader: ActivitySharingLoader

  init() {
    loader = ActivitySharingLoader(clock: clock, pause: .seconds(30))
  }

  private func store(_ account: Account) -> ActivitySharingStore {
    ActivitySharingStore(file: file, access: account, loader: loader)
  }

  @Test func anAccountThatNeverChoseSharesAsBefore() async throws {
    let account = Account(server: .missing)
    let room = FakeActivityRoom()
    #expect(await store(account).shares() == true)

    try await store(account).markRead(room)
    await store(account).setTyping(true, in: room)

    #expect(room.sent == [.read(.read), .typing(true)])
  }

  @Test func sharingOffSendsAPrivateReceiptAndNoTyping() async throws {
    let account = Account(server: .content(Self.off))
    let room = FakeActivityRoom()
    #expect(await store(account).shares() == false)

    try await store(account).markRead(room)
    await store(account).setTyping(true, in: room)

    #expect(room.sent == [.read(.readPrivate), .typing(false)])
  }

  @Test func nothingWaitsForTheServerAndOneRequestServesEveryone() async throws {
    let account = Account(server: .missing, isHeld: true)
    let room = FakeActivityRoom()

    await store(account).setTyping(true, in: room)
    await store(account).setTyping(true, in: room)
    await store(account).setTyping(false, in: room)
    try await store(account).markRead(room)

    #expect(room.sent == [.typing(false), .typing(false), .typing(false), .read(.readPrivate)])
    account.release()
    await loader.settled()
    #expect(account.requests == 1)
    #expect(await store(account).policy().sendsPublicReceipts)
  }

  @Test func aFailedLoadIsNotRepeatedAtOnce() async {
    let account = Account(server: .unavailable)

    for _ in 0..<3 {
      _ = await store(account).policy()
      await loader.settled()
    }
    #expect(account.requests == 1)

    clock.advance(by: .seconds(31))
    _ = await store(account).policy()
    await loader.settled()
    #expect(account.requests == 2)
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

  @Test func anAnswerAskedBeforeTheChoiceIsDropped() async throws {
    try await store(Account(server: .missing)).set(false)
    let account = Account(server: .content(Self.on), stored: Self.on, isHeld: true)
    _ = await store(account).policy()

    try await store(Account(server: .missing)).set(false)
    account.release()

    #expect(await store(Account(server: .unavailable)).shares() == false)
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
    private var isHeld: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var asked = 0
    private let refusesWrites: Bool

    init(
      server: AccountDataRead, stored: String? = nil, refusesWrites: Bool = false,
      isHeld: Bool = false
    ) {
      self.server = server
      synced = stored
      self.refusesWrites = refusesWrites
      self.isHeld = isHeld
    }

    var requests: Int { lock.withLock { asked } }

    var stored: String? {
      get { lock.withLock { synced } }
      set { lock.withLock { synced = newValue } }
    }

    func release() {
      let resumed = lock.withLock {
        isHeld = false
        defer { waiting = [] }
        return waiting
      }
      for continuation in resumed { continuation.resume() }
    }

    func storedAccountData(eventType: String) async -> String? { stored }

    func serverAccountData(eventType: String) async -> AccountDataRead {
      await withCheckedContinuation { continuation in
        let goesOn = lock.withLock {
          asked += 1
          if isHeld { waiting.append(continuation) }
          return !isHeld
        }
        if goesOn { continuation.resume() }
      }
      return lock.withLock { server }
    }

    func setAccountData(eventType: String, content: String) async throws {
      guard !refusesWrites else { throw AccountDataError.notSignedIn }
      lock.withLock { server = .content(content) }
    }
  }

  private final class ManualClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { instant } }
    var minimumResolution: Duration { .zero }

    func advance(by duration: Duration) {
      lock.withLock { instant = instant.advanced(by: duration) }
    }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {}
  }
}
