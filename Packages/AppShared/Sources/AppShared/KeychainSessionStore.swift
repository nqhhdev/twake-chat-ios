import Foundation
import Security

public struct StoredSession: Codable, Sendable, Equatable {
  public let userId: String
  public let deviceId: String
  public let homeserverURL: URL
  public let accessToken: String
  public let refreshToken: String?
  public let slidingSyncVersion: String?
  public let authenticationIssuer: URL?
  public let oauthData: String?

  public init(
    userId: String, deviceId: String, homeserverURL: URL, accessToken: String,
    refreshToken: String?, slidingSyncVersion: String? = nil, authenticationIssuer: URL? = nil,
    oauthData: String? = nil
  ) {
    self.userId = userId
    self.deviceId = deviceId
    self.homeserverURL = homeserverURL
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.slidingSyncVersion = slidingSyncVersion
    self.authenticationIssuer = authenticationIssuer
    self.oauthData = oauthData
  }
}

extension StoredSession: CustomStringConvertible, CustomDebugStringConvertible {
  public var description: String {
    "StoredSession(userId: \(userId), deviceId: \(deviceId), homeserverURL: \(homeserverURL.absoluteString), tokens: <redacted>)"
  }

  public var debugDescription: String { description }
}

public struct KeychainSessionStoreError: Error, Sendable, Equatable {
  public let status: OSStatus

  public init(status: OSStatus) {
    self.status = status
  }
}

public struct KeychainSessionStore: Sendable {
  public static let defaultAccount = "session"

  private let service: String
  private let accessGroup: String
  private let account: String
  private let items: any KeychainItems

  public init(
    service: String, accessGroup: String, account: String = defaultAccount,
    items: any KeychainItems = SystemKeychainItems()
  ) {
    self.service = service
    self.accessGroup = accessGroup
    self.account = account
    self.items = items
  }

  public func save(_ session: StoredSession) throws {
    let data = try encode(session)
    let label = Self.label(for: session)
    let status = update(data, label: label, matching: baseQuery())
    switch status {
    case errSecSuccess:
      return
    case errSecItemNotFound:
      var add = baseQuery()
      add[kSecValueData as String] = data
      add[kSecAttrLabel as String] = label
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let addStatus = items.add(add)
      switch addStatus {
      case errSecSuccess:
        return
      case errSecDuplicateItem:
        let retryStatus = update(data, label: label, matching: baseQuery())
        guard retryStatus == errSecSuccess else {
          throw KeychainSessionStoreError(status: retryStatus)
        }
      default:
        throw KeychainSessionStoreError(status: addStatus)
      }
    default:
      throw KeychainSessionStoreError(status: status)
    }
  }

  @discardableResult
  public func saveRefreshedTokens(_ session: StoredSession) throws -> Bool {
    var query = baseQuery()
    query[kSecAttrLabel as String] = Self.label(for: session)
    let status = update(try encode(session), label: Self.label(for: session), matching: query)
    switch status {
    case errSecSuccess: return true
    case errSecItemNotFound: return false
    default: throw KeychainSessionStoreError(status: status)
    }
  }

  private func encode(_ session: StoredSession) throws -> Data {
    do {
      return try JSONEncoder().encode(session)
    } catch {
      throw KeychainSessionStoreError(status: errSecParam)
    }
  }

  private static func label(for session: StoredSession) -> String {
    "\(session.userId)\n\(session.deviceId)"
  }

  private func update(_ data: Data, label: String, matching query: [String: Any]) -> OSStatus {
    let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrLabel as String: label]
    return items.update(query, to: attributes)
  }

  public func load() throws -> StoredSession? {
    var query = baseQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = items.copyMatching(query, into: &result)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data else {
        throw KeychainSessionStoreError(status: errSecDecode)
      }
      do {
        return try JSONDecoder().decode(StoredSession.self, from: data)
      } catch {
        throw KeychainSessionStoreError(status: errSecDecode)
      }
    case errSecItemNotFound:
      return nil
    default:
      throw KeychainSessionStoreError(status: status)
    }
  }

  public func delete() throws {
    let status = items.delete(baseQuery())
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainSessionStoreError(status: status)
    }
  }

  private func baseQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrAccessGroup as String: accessGroup,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }
}
