import Foundation

public struct IdentityPolicy: Sendable, Equatable, Hashable, Identifiable {
  public let id: String
  public let title: String
  public let url: URL

  public init(id: String, title: String, url: URL) {
    self.id = id
    self.title = title
    self.url = url
  }
}

public enum IdentityServerStatus: Sendable, Equatable {
  case unavailable
  case needsConsent(server: String, policies: [IdentityPolicy])
  case ready
}

public enum IdentityError: Error, Sendable, Equatable {
  case notSignedIn
  case unavailable
  case termsNotAccepted
  case requestFailed
}

public struct ContactMatchRequest: Sendable, Equatable {
  public let addresses: [ContactAddress]
  public let historyToken: Data?
  public let isLimitedAccess: Bool
  public var isFullPass: Bool
  public var isUserRefresh = false

  public init(
    addresses: [ContactAddress], historyToken: Data? = nil, isLimitedAccess: Bool = false,
    isFullPass: Bool = false
  ) {
    self.addresses = addresses
    self.historyToken = historyToken
    self.isLimitedAccess = isLimitedAccess
    self.isFullPass = isFullPass
  }
}

public struct ContactMatches: Sendable, Equatable {
  public let answered: Set<ContactAddress>
  public let userIds: [ContactAddress: String]
  public let historyToken: Data?

  public init(
    answered: Set<ContactAddress> = [], userIds: [ContactAddress: String] = [:],
    historyToken: Data? = nil
  ) {
    self.answered = answered
    self.userIds = userIds
    self.historyToken = historyToken
  }
}

public protocol IdentityRepository: Sendable {
  func status() async -> IdentityServerStatus

  func acceptTerms(_ policies: [IdentityPolicy]) async throws(IdentityError)

  func lookup(_ addresses: [ContactAddress]) async throws(IdentityError) -> [ContactAddress: String]

  func cachedContactMatches(_ request: ContactMatchRequest) async -> ContactMatches

  func matchContacts(
    _ request: ContactMatchRequest, onPage: @Sendable (ContactMatches) async -> Void
  ) async throws(IdentityError) -> ContactMatches

  func forgetContactMatches() async

  func invite(_ address: ContactAddress, roomId: String) async throws(IdentityError)

  func startDirectChat(inviting address: ContactAddress) async throws(IdentityError) -> String
}

public struct AddressBookContact: Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let emails: [String]
  public let phones: [String]

  public init(id: String, name: String, emails: [String], phones: [String]) {
    self.id = id
    self.name = name
    self.emails = emails
    self.phones = phones
  }

  public func addresses(regionCode: String?) -> [ContactAddress] {
    var seen = Set<ContactAddress>()
    return
      (emails.compactMap(ContactAddress.email)
      + phones.compactMap { ContactAddress.phone($0, regionCode: regionCode) })
      .filter { seen.insert($0).inserted }
  }
}

public enum AddressBookAccess: Sendable, Equatable {
  case notDetermined
  case granted
  case limited
  case denied
}

public protocol AddressBook: Sendable {
  func access() async -> AddressBookAccess

  func requestAccess() async -> Bool

  func contacts() async -> [AddressBookContact]

  func historyToken() async -> Data?

  func historyExpired(since token: Data) async -> Bool
}
