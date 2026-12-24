import Domain
import Foundation
import People
import Testing

@testable import MatrixData

private final class Requests: @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0
  var count: Int { lock.withLock { _count } }
  func add() { lock.withLock { _count += 1 } }
}

private actor CachingIdentity: IdentityRepository {
  private let requests: Requests
  private let matcher: ContactMatcher
  private let terms = IdentityTerms()

  init(requests: Requests, cache: ContactMatchCache) {
    self.requests = requests
    matcher = ContactMatcher(userId: "@me:example.org", cache: cache)
  }

  func status() async -> IdentityServerStatus {
    await terms.status(
      server: "id.example.org",
      fetch: { [requests] () async throws(IdentityError) in
        requests.add()
        return []
      }, accepted: { [] })
  }

  func cachedContactMatches(_ request: ContactMatchRequest) async -> ContactMatches {
    await matcher.cached(request)
  }

  func matchContacts(
    _ request: ContactMatchRequest, onPage: @Sendable (ContactMatches) async -> Void
  ) async throws(IdentityError) -> ContactMatches {
    let server = ContactMatcher.Server(
      id: "https://id.example.org",
      pepper: { [requests] () async throws(IdentityError) in
        requests.add()
        return "pepper"
      },
      lookup: { [requests] (_, _) async throws(IdentityError) in
        requests.add()
        return .mappings([:])
      })
    return try await matcher.match(request, server: server, onPage: onPage)
  }

  func forgetContactMatches() async {}
  func acceptTerms(_ policies: [IdentityPolicy]) async throws(IdentityError) {}
  func lookup(_ addresses: [ContactAddress]) async throws(IdentityError)
    -> [ContactAddress: String]
  { [:] }
  func invite(_ address: ContactAddress, roomId: String) async throws(IdentityError) {}
  func startDirectChat(inviting address: ContactAddress) async throws(IdentityError) -> String {
    ""
  }
}

private struct Book: AddressBook {
  let entries: [AddressBookContact]
  func access() async -> AddressBookAccess { .granted }
  func requestAccess() async -> Bool { true }
  func contacts() async -> [AddressBookContact] { entries }
  func historyToken() async -> Data? { Data([1]) }
  func historyExpired(since token: Data) async -> Bool { false }
}

@MainActor
struct ContactsSecondVisitTests {
  @Test func aSecondVisitShowsRowsWithoutAnyIdentityRequest() async {
    let cache = ContactMatchCache(
      container: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    let requests = Requests()
    let book = Book(entries: [
      AddressBookContact(id: "1", name: "Alice", emails: ["alice@example.org"], phones: [])
    ])
    let identity = CachingIdentity(requests: requests, cache: cache)
    let contacts = PhoneContactsViewModel(addressBook: book, identity: identity)
    await contacts.load()
    #expect(requests.count == 3)
    await contacts.load()
    #expect(requests.count == 3)
    #expect(contacts.invitable.map(\.contact.name) == ["Alice"])
  }
}
