import Domain
import Foundation
import Testing

@MainActor
@Suite struct PersonCallerTests {
  private let people = DirectChats()
  private let started = Started()
  private let alice = Person(id: "@alice:example.org", displayName: "Alice")

  private func caller(
    available: Bool = true, mayStart: @escaping @MainActor () -> Bool = { true }
  ) -> PersonCaller {
    PersonCaller(
      ownUserId: "@me:example.org", people: people, callsAvailable: { available },
      mayStart: mayStart, start: { [started] in started.calls.append($0) })
  }

  @Test func startsInTheExistingDirectChat() async throws {
    people.existing = ["@alice:example.org": "!old"]

    try await caller().call(alice, isVoice: true)

    #expect(started.calls == [PersonCall(roomId: "!old", name: "Alice", isVoice: true)])
    #expect(people.created.isEmpty)
  }

  @Test func createsTheDirectChatFirst() async throws {
    try await caller().call(alice, isVoice: false)

    #expect(people.created == ["@alice:example.org"])
    #expect(started.calls == [PersonCall(roomId: "!new", name: "Alice", isVoice: nil)])
  }

  @Test func aFailedCreationStartsNoCall() async {
    people.fails = true
    let caller = caller()

    await #expect(throws: PeopleError.requestFailed) {
      try await caller.call(alice, isVoice: true)
    }

    #expect(started.calls.isEmpty)
  }

  @Test func canBeTriedAgainAfterAFailure() async throws {
    people.fails = true
    let caller = caller()
    try? await caller.call(alice, isVoice: true)
    people.fails = false

    try await caller.call(alice, isVoice: true)

    #expect(started.calls.count == 1)
  }

  @Test func aDoubleTapMakesOneChatAndOneCall() async throws {
    let (gate, release) = AsyncStream<Void>.makeStream()
    people.gate = gate
    let caller = caller()

    let first = Task { try await caller.call(alice, isVoice: true) }
    while people.created.isEmpty { await Task.yield() }
    try await caller.call(alice, isVoice: false)
    release.finish()
    try await first.value

    #expect(people.created.count == 1)
    #expect(started.calls.map(\.isVoice) == [true])
  }

  enum Interruption: CaseIterable { case leaving, stopping, locking }

  @Test(arguments: Interruption.allCases)
  func startsNoCallOnceInterruptedDuringTheWait(_ interruption: Interruption) async throws {
    let (gate, release) = AsyncStream<Void>.makeStream()
    people.gate = gate
    let lock = Lock()
    let caller = caller(mayStart: { !lock.isLocked })

    let call = Task { try await caller.call(alice, isVoice: true) }
    while people.created.isEmpty { await Task.yield() }
    switch interruption {
    case .leaving: call.cancel()
    case .stopping: caller.stop()
    case .locking: lock.isLocked = true
    }
    release.finish()
    try await call.value

    #expect(people.created.count == 1)
    #expect(started.calls.isEmpty)
  }

  @Test func doesNothingWhereCallsAreUnavailable() async throws {
    let caller = caller(available: false)

    try await caller.call(alice, isVoice: true)

    #expect(await !caller.isAvailable())
    #expect(people.created.isEmpty)
    #expect(started.calls.isEmpty)
  }

  @Test(arguments: ["@me:example.org", "", "alice@example.org"])
  func offersNoCallToYourselfOrWithoutAMatrixID(id: String) async throws {
    let caller = caller()

    try await caller.call(Person(id: id, displayName: nil), isVoice: true)

    #expect(!caller.canCall(id))
    #expect(people.created.isEmpty)
    #expect(started.calls.isEmpty)
  }
}

@MainActor
private final class Lock {
  var isLocked = false
}

@MainActor
private final class Started {
  var calls: [PersonCall] = []
}

private final class DirectChats: PeopleRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var state = (existing: [String: String](), created: [String](), fails: false)
  private var waiting: AsyncStream<Void>?

  var existing: [String: String] {
    get { lock.withLock { state.existing } }
    set { lock.withLock { state.existing = newValue } }
  }
  var fails: Bool {
    get { lock.withLock { state.fails } }
    set { lock.withLock { state.fails = newValue } }
  }
  var gate: AsyncStream<Void>? {
    get { lock.withLock { waiting } }
    set { lock.withLock { waiting = newValue } }
  }
  var created: [String] { lock.withLock { state.created } }

  func search(_ text: String) async throws(PeopleError) -> [Person] { [] }

  func directChat(with userId: String) async throws(PeopleError) -> String {
    throw .requestFailed
  }

  func callableDirectChat(with userId: String) async throws(PeopleError) -> String {
    if let room = existing[userId] { return room }
    lock.withLock { state.created.append(userId) }
    if let gate { for await _ in gate {} }
    if fails { throw .requestFailed }
    return "!new"
  }

  func createGroup(name: String, inviting userIds: [String]) async throws(PeopleError) -> String {
    throw .requestFailed
  }
}
