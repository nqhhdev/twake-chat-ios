import Domain
import Foundation
import Testing

@testable import MatrixData

private final class Server: @unchecked Sendable {
  private let lock = NSLock()
  private var _pepper = "p1"
  private var _known: [String: String] = [:]
  private var _requests = 0
  private var _sent: [[String]] = []
  private var _hashed: [String] = []
  private var _date = Date(timeIntervalSinceReferenceDate: 0)
  private var _failingBatch: Int?
  private var _duringLookup: (@Sendable () -> Void)?

  var pepper: String {
    get { lock.withLock { _pepper } }
    set { lock.withLock { _pepper = newValue } }
  }
  var failingBatch: Int? {
    get { lock.withLock { _failingBatch } }
    set { lock.withLock { _failingBatch = newValue } }
  }
  var duringLookup: (@Sendable () -> Void)? {
    get { lock.withLock { _duringLookup } }
    set { lock.withLock { _duringLookup = newValue } }
  }
  var requests: Int { lock.withLock { _requests } }
  var sent: [[String]] { lock.withLock { _sent } }
  var hashed: [String] { lock.withLock { _hashed } }

  func know(_ address: ContactAddress, as userId: String) {
    lock.withLock { _known[address.address] = userId }
  }

  func advance(hours: Double) {
    lock.withLock { _date += hours * 3600 }
  }

  func reset() {
    lock.withLock {
      _requests = 0
      _sent = []
      _hashed = []
    }
  }

  func matcher(_ cache: ContactMatchCache, userId: String = "@me:example.org") -> ContactMatcher {
    ContactMatcher(
      userId: userId, cache: cache, now: { self.lock.withLock { self._date } },
      hash: { address, pepper in
        self.lock.withLock { self._hashed.append(address.address) }
        return "\(pepper)|\(address.address.hashValue)"
      })
  }

  func endpoint(_ id: String = "https://id.example.org") -> ContactMatcher.Server {
    ContactMatcher.Server(
      id: id,
      pepper: { () async throws(IdentityError) in
        self.lock.withLock {
          self._requests += 1
          return self._pepper
        }
      },
      lookup: { (hashes, pepper) async throws(IdentityError) in
        self.duringLookup?()
        let (fails, current, known) = self.lock.withLock {
          self._requests += 1
          self._sent.append(hashes)
          return (self._sent.count == self._failingBatch, self._pepper, self._known)
        }
        if fails { throw .requestFailed }
        guard pepper == current else { return .invalidPepper }
        let mappings = known.map { ("\(current)|\($0.key.hashValue)", $0.value) }
        return .mappings(
          Dictionary(uniqueKeysWithValues: mappings).filter { hashes.contains($0.key) })
      })
  }
}

struct ContactMatcherTests {
  private let container = FileManager.default.temporaryDirectory.appending(
    path: UUID().uuidString, directoryHint: .isDirectory)
  private let server = Server()
  private let alice = ContactAddress.email("alice@example.org")!
  private let bob = ContactAddress.email("bob@example.org")!
  private let carol = ContactAddress.phone("+33611223344", regionCode: nil)!
  private var cache: ContactMatchCache { ContactMatchCache(container: container) }

  private func request(
    _ addresses: [ContactAddress], token: Data? = nil, limited: Bool = false, full: Bool = false
  ) -> ContactMatchRequest {
    ContactMatchRequest(
      addresses: addresses, historyToken: token, isLimitedAccess: limited, isFullPass: full)
  }

  private var many: [ContactAddress] {
    (0..<501).map { ContactAddress.email("u\($0)@example.org")! }
  }

  private func match(
    _ matcher: ContactMatcher, _ addresses: [ContactAddress], full: Bool = false,
    on id: String = "https://id.example.org"
  ) async throws -> ContactMatches {
    try await matcher.match(
      request(addresses, full: full), server: server.endpoint(id), onPage: { _ in })
  }

  @Test func theSameBookWithinADayAsksNothingAndHashesEachAddressOnce() async throws {
    server.know(alice, as: "@alice:example.org")
    let shared = cache
    let matcher = server.matcher(shared)
    _ = try await match(matcher, [alice, bob, alice])
    #expect(server.hashed.sorted() == [alice.address, bob.address])
    server.advance(hours: 23)
    server.reset()
    let again = try await match(matcher, [alice, bob])
    #expect(server.requests == 0)
    #expect(server.hashed.isEmpty)
    #expect(again.userIds == [alice: "@alice:example.org"])
    #expect(again.answered == [alice, bob])
    let relaunched = await server.matcher(shared).cached(request([alice, bob]))
    #expect(relaunched == again)
    #expect(server.requests == 0)
  }

  @Test func onlyAnAddedAddressIsLookedUp() async throws {
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice, bob])
    server.reset()
    let matches = try await match(matcher, [alice, carol])
    #expect(server.sent.map(\.count) == [1])
    #expect(server.hashed == [carol.address])
    #expect(matches.answered == [alice, carol])
    server.reset()
    _ = try await match(matcher, [alice, bob, carol])
    #expect(server.sent.map(\.count) == [1])
  }

  @Test func everythingIsLookedUpAfterADayOrAnExpiredHistory() async throws {
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice, bob])
    server.advance(hours: 24)
    server.reset()
    _ = try await match(matcher, [alice, bob])
    #expect(server.sent.map(\.count) == [2])
    server.reset()
    _ = try await match(matcher, [alice, bob], full: true)
    #expect(server.sent.map(\.count) == [2])
  }

  @Test func aNewPepperInvalidatesEveryAnswer() async throws {
    server.know(alice, as: "@alice:example.org")
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice])
    server.pepper = "p2"
    server.reset()
    let matches = try await match(matcher, [alice, bob])
    #expect(server.sent.map(\.count) == [1, 2])
    #expect(matches.userIds == [alice: "@alice:example.org"])
    #expect(cache.record(of: "@me:example.org")?.pepper == "p2")
  }

  @Test func aNewPepperDropsTheCacheEvenWhenTheLookupThenFails() async throws {
    server.know(alice, as: "@alice:example.org")
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice])
    server.pepper = "p2"
    server.reset()
    server.failingBatch = 2
    await #expect(throws: IdentityError.requestFailed) {
      try await match(matcher, [alice, bob])
    }
    #expect(cache.record(of: "@me:example.org") == nil)
  }

  @Test func aHashAlgorithmThatIsNoLongerOfferedDropsTheCache() async throws {
    let shared = cache
    let matcher = server.matcher(shared)
    _ = try await match(matcher, [alice])
    server.advance(hours: 24)
    let endpoint = ContactMatcher.Server(
      id: "https://id.example.org",
      pepper: { () async throws(IdentityError) in throw .unavailable },
      lookup: { _, _ in .mappings([:]) })
    await #expect(throws: IdentityError.unavailable) {
      try await matcher.match(request([alice]), server: endpoint, onPage: { _ in })
    }
    #expect(shared.record(of: "@me:example.org") == nil)
  }

  @Test func twoThousandContactsCostNothingOnTheSecondVisit() async throws {
    let addresses = (0..<2000).flatMap { index in
      [
        ContactAddress.email("u\(index)@example.org")!,
        ContactAddress.phone("+336\(10_000_000 + index)", regionCode: nil)!,
      ]
    }
    let shared = cache
    let matcher = server.matcher(shared)
    _ = try await match(matcher, addresses)
    #expect(server.hashed.count == 4000)
    #expect(server.sent.map(\.count) == Array(repeating: 500, count: 8))
    server.reset()
    #expect(await matcher.cached(request(addresses)).answered.count == 4000)
    _ = try await match(matcher, addresses)
    #expect(server.requests == 0)
    #expect(server.hashed.isEmpty)
    _ = try await match(server.matcher(shared), addresses)
    #expect(server.requests == 0)
    #expect(server.hashed.count == 4000)
  }

  @Test func anotherIdentityServerIsAskedEverything() async throws {
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice, bob])
    server.reset()
    _ = try await match(matcher, [alice, bob], on: "https://other.example.org")
    #expect(server.sent.map(\.count) == [2])
  }

  @Test func aFailedBatchKeepsTheOthersAndNeverCountsAsNoMatch() async throws {
    server.failingBatch = 2
    let matcher = server.matcher(cache)
    await #expect(throws: IdentityError.requestFailed) { try await match(matcher, many) }
    #expect(cache.record(of: "@me:example.org")?.answers.count == 500)
    server.failingBatch = nil
    server.reset()
    let matches = try await match(matcher, many)
    #expect(server.sent.map(\.count) == [1])
    #expect(matches.answered.count == 501)
  }

  @Test func anInterruptedFullPassMovesNothingForwardAndAsksOnlyTheRest() async throws {
    let matcher = server.matcher(cache)
    let first = Data([1])
    _ = try await matcher.match(
      request(many, token: first), server: server.endpoint(), onPage: { _ in })
    let passedAt = cache.record(of: "@me:example.org")?.fullPassAt
    server.advance(hours: 25)
    server.reset()
    server.failingBatch = 2
    await #expect(throws: IdentityError.requestFailed) {
      try await matcher.match(
        request(many, token: Data([2])), server: server.endpoint(), onPage: { _ in })
    }
    let partial = cache.record(of: "@me:example.org")
    #expect(partial?.fullPassAt == passedAt)
    #expect(partial?.historyToken == first)
    server.failingBatch = nil
    server.advance(hours: 1)
    server.reset()
    _ = try await match(matcher, many)
    #expect(server.sent.map(\.count) == [1])
    let complete = cache.record(of: "@me:example.org")
    #expect(complete?.unfinished == nil)
    #expect(complete?.fullPassAt == passedAt.map { $0 + 25 * 3600 })
  }

  @Test func aPullToRefreshAsksEverythingAgain() async throws {
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice, bob])
    server.know(bob, as: "@bob:example.org")
    server.reset()
    var pulled = request([alice, bob])
    pulled.isUserRefresh = true
    let matches = try await matcher.match(pulled, server: server.endpoint(), onPage: { _ in })
    #expect(server.sent.map(\.count) == [2])
    #expect(matches.userIds == [bob: "@bob:example.org"])
  }

  @Test func rowsArriveAPageAtATime() async throws {
    let many = (0..<501).map { ContactAddress.email("u\($0)@example.org")! }
    let pages = Pages()
    _ = try await server.matcher(cache).match(
      request(many), server: server.endpoint(), onPage: { await pages.add($0.answered.count) })
    #expect(await pages.counts == [500, 501])
  }

  @Test func aLimitedAccessThatShrinksEmptiesTheCache() async throws {
    let matcher = server.matcher(cache)
    _ = try await match(matcher, [alice, bob])
    let grown = await matcher.cached(request([alice, bob, carol], limited: true))
    #expect(grown.answered == [alice, bob])
    let shrunk = await matcher.cached(request([alice], limited: true))
    #expect(shrunk.answered.isEmpty)
    #expect(cache.record(of: "@me:example.org") == nil)
  }

  @Test(arguments: [false, true])
  func aLookupRunningWhileTheCacheIsEmptiedDoesNotWriteItBack(everyAccount: Bool) async throws {
    let shared = cache
    server.duringLookup = {
      if everyAccount { shared.removeAll() } else { shared.remove("@me:example.org") }
    }
    _ = try await match(server.matcher(shared), [alice])
    #expect(shared.record(of: "@me:example.org") == nil)
  }

  @Test func anAccountNeverSeesAnotherOnesMatches() async throws {
    server.know(alice, as: "@alice:example.org")
    let shared = cache
    _ = try await match(server.matcher(shared), [alice])
    let other = await server.matcher(shared, userId: "@you:example.org").cached(request([alice]))
    #expect(other.answered.isEmpty)
    shared.remove("@me:example.org")
    #expect(await server.matcher(shared).cached(request([alice])).answered.isEmpty)
  }

  @Test func signingOutAndHidingFromEveryoneEmptyThatAccountOnly() async throws {
    let shared = cache
    for userId in ["@me:example.org", "@you:example.org"] {
      _ = try await match(server.matcher(shared, userId: userId), [alice])
    }
    shared.sessionChanged(.signedIn(userId: "@me:example.org"))
    shared.visibilityChanged(to: .contacts, of: "@me:example.org")
    #expect(shared.record(of: "@me:example.org") != nil)
    shared.visibilityChanged(to: .nobody, of: "@me:example.org")
    #expect(shared.record(of: "@me:example.org") == nil)
    #expect(shared.record(of: "@you:example.org") != nil)
    shared.sessionChanged(.signedOut(userId: "@you:example.org"))
    #expect(shared.record(of: "@you:example.org") == nil)
  }

  @Test func termsThatAreNotAcceptedEmptyThatAccountOnly() async throws {
    let shared = cache
    for userId in ["@me:example.org", "@you:example.org"] {
      _ = try await match(server.matcher(shared, userId: userId), [alice])
    }
    shared.termsChecked(.ready, of: "@me:example.org")
    shared.termsChecked(.unavailable, of: "@me:example.org")
    #expect(shared.record(of: "@me:example.org") != nil)
    shared.termsChecked(
      .needsConsent(server: "id.example.org", policies: []), of: "@me:example.org")
    #expect(shared.record(of: "@me:example.org") == nil)
    #expect(shared.record(of: "@you:example.org") != nil)
  }

  @Test func theFileHoldsNoAddressAndStaysOutOfBackups() async throws {
    server.know(alice, as: "@alice:example.org")
    let shared = cache
    _ = try await ContactMatcher(userId: "@me:example.org", cache: shared).match(
      request([alice, carol]),
      server: ContactMatcher.Server(
        id: "https://id.example.org", pepper: { "p1" }, lookup: { _, _ in .mappings([:]) }),
      onPage: { _ in })
    let file = shared.file("@me:example.org")
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(!text.contains("alice"))
    #expect(!text.contains("33611223344"))
    let folder = file.deletingLastPathComponent()
    let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test(arguments: [#"{}"#, "<html>", #"{"mappings":[]}"#])
  func anUnreadableAnswerIsAFailureNotNoMatch(body: String) async throws {
    let transport: IdentityService.Transport = { _ in (200, Data(body.utf8)) }
    let base = URL(string: "https://id.example.org")!
    let service = try #require(IdentityService(baseURL: base, transport: transport))
    await #expect(throws: IdentityError.requestFailed) {
      try await service.lookup(hashes: ["h"], pepper: "p", token: "t")
    }
  }

  @Test func acceptedTermsThatCannotBeReadAreNeitherRefusedNorKept() async {
    let terms = IdentityTerms()
    let policy = IdentityPolicy(
      id: "tos", title: "Terms", url: URL(string: "https://id.example.org/tos")!)
    func status(_ answer: (Int, Data)?) async -> IdentityServerStatus {
      await terms.status(
        server: "id.example.org",
        fetch: { () async throws(IdentityError) in [policy] },
        accepted: { IdentityServerProxy.acceptedTerms(from: answer) })
    }
    let needed = IdentityServerStatus.needsConsent(server: "id.example.org", policies: [policy])
    let accepted = Data(#"{"accepted":["https://id.example.org/tos"]}"#.utf8)
    #expect(await status(nil) == .unavailable)
    #expect(await status((500, Data())) == .unavailable)
    #expect(await status((200, Data("oops".utf8))) == .unavailable)
    #expect(await status((404, Data())) == needed)
    #expect(await status((200, accepted)) == .ready)
    #expect(await status(nil) == .ready)
  }

  @Test func theTermsAreFetchedOnceUntilTheServerSaysTheyAreNotSigned() async {
    let fetches = Pages()
    let terms = IdentityTerms()
    func status() async -> IdentityServerStatus {
      await terms.status(
        server: "id.example.org",
        fetch: { () async throws(IdentityError) in
          await fetches.add(1)
          return []
        }, accepted: { [] })
    }
    #expect(await status() == .ready)
    #expect(await status() == .ready)
    #expect(await fetches.counts.count == 1)
    await terms.forget()
    #expect(await status() == .ready)
    #expect(await fetches.counts.count == 2)
  }
}

private actor Pages {
  var counts: [Int] = []

  func add(_ count: Int) {
    counts.append(count)
  }
}
