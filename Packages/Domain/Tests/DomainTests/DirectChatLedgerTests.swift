import Domain
import Foundation
import Testing

@Suite struct DirectChatLedgerTests {
  private let ledger = DirectChatLedger()
  private let server = Server()

  private func chat(account: String = "@me", ready: Bool) async throws(PeopleError) -> String {
    try await ledger.callableChat(
      account: account, userId: "@alice", steps: server.steps,
      waitUntilReady: { [server] roomId in
        server.waited(roomId)
        return ready
      })
  }

  private func message(account: String = "@me") async throws(PeopleError) -> String {
    try await ledger.directChat(account: account, userId: "@alice", steps: server.steps)
  }

  @Test func aRetryAfterATimeoutWaitsAgainForTheSameRoom() async throws {
    await #expect(throws: PeopleError.requestFailed) { try await chat(ready: false) }
    await #expect(throws: PeopleError.requestFailed) { try await chat(ready: false) }

    #expect(try await chat(ready: true) == "!1")
    #expect(try await message() == "!1")
    #expect(server.creations == 1)
    #expect(server.waits == ["!1", "!1", "!1"])
  }

  @Test func aRoomThatShowsUpAfterATimeoutStillWaits() async throws {
    _ = try? await chat(ready: false)
    server.found = "!1"

    await #expect(throws: PeopleError.requestFailed) { try await chat(ready: false) }
  }

  @Test func aChatMadeElsewhereDoesNotWait() async throws {
    server.found = "!old"

    #expect(try await chat(ready: false) == "!old")
    #expect(server.creations == 0)
    #expect(server.waits.isEmpty)
  }

  @Test func overlappingRequestsMakeOneRoom() async throws {
    let (gate, release) = AsyncStream<Void>.makeStream()
    server.gate = gate

    let first = Task { try await message() }
    while server.creations == 0 { await Task.yield() }
    let second = Task { try await message() }
    for _ in 0..<100 { await Task.yield() }
    release.finish()

    #expect(try await first.value == "!1")
    #expect(try await second.value == "!1")
    #expect(server.creations == 1)
  }

  @Test func aLeftRoomIsReplaced() async throws {
    #expect(try await message() == "!1")
    server.left = ["!1"]

    #expect(try await message() == "!2")
  }

  @Test func eachAccountHasItsOwnRoom() async throws {
    #expect(try await message(account: "@me") == "!1")
    #expect(try await message(account: "@other") == "!2")
  }

  @Test func aFailedCreationIsNotRemembered() async throws {
    server.fails = true
    await #expect(throws: PeopleError.requestFailed) { try await message() }
    server.fails = false

    #expect(try await message() == "!2")
  }
}

private final class Server: @unchecked Sendable {
  private let lock = NSLock()
  private var state = (
    found: String?.none, left: Set<String>(), fails: false, creations: 0, waits: [String]()
  )
  private var waiting: AsyncStream<Void>?

  var found: String? {
    get { lock.withLock { state.found } }
    set { lock.withLock { state.found = newValue } }
  }
  var left: Set<String> {
    get { lock.withLock { state.left } }
    set { lock.withLock { state.left = newValue } }
  }
  var fails: Bool {
    get { lock.withLock { state.fails } }
    set { lock.withLock { state.fails = newValue } }
  }
  var gate: AsyncStream<Void>? {
    get { lock.withLock { waiting } }
    set { lock.withLock { waiting = newValue } }
  }
  var creations: Int { lock.withLock { state.creations } }
  var waits: [String] { lock.withLock { state.waits } }

  func waited(_ roomId: String) {
    lock.withLock { state.waits.append(roomId) }
  }

  var steps: DirectChatSteps {
    DirectChatSteps(
      find: { self.found },
      create: { () async throws(PeopleError) -> String in
        let number = self.lock.withLock {
          self.state.creations += 1
          return self.state.creations
        }
        if let gate = self.gate { for await _ in gate {} }
        if self.fails { throw .requestFailed }
        return "!\(number)"
      },
      isLeft: { self.left.contains($0) })
  }
}
