import Foundation

public struct FocusFilter: Codable, Sendable, Equatable {
  public let accounts: [String]

  public init(accounts: [String]) {
    self.accounts = accounts
  }

  public static func silences(
    userId: String?, isRing: Bool, stored: Data?, accounts listed: AccountList
  ) -> Bool {
    guard !isRing, let userId, listed.account(userId: userId) != nil, let stored,
      let filter = try? JSONDecoder().decode(FocusFilter.self, from: stored),
      !filter.accounts.isEmpty,
      filter.accounts.allSatisfy({ listed.account(userId: $0) != nil })
    else { return false }
    return !filter.accounts.contains(userId)
  }
}

public struct FocusFilterStore: Sendable {
  static let key = "focusFilter.accounts"

  private let suiteName: String

  public init(suiteName: String) {
    self.suiteName = suiteName
  }

  public static func inAppGroup() -> FocusFilterStore {
    FocusFilterStore(suiteName: AppGroupContainer.defaultGroupIdentifier)
  }

  private var defaults: UserDefaults? { SharedDefaults.open(suiteName) }

  public func data() -> Data? { defaults?.data(forKey: Self.key) }

  public func record(_ filter: FocusFilter) {
    if filter.accounts.isEmpty {
      defaults?.removeObject(forKey: Self.key)
    } else {
      defaults?.set(try? JSONEncoder().encode(filter), forKey: Self.key)
    }
  }
}
