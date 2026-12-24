import Foundation
import Security

public protocol KeychainItems: Sendable {
  func add(_ attributes: [String: Any]) -> OSStatus
  func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus
  func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus
  func delete(_ query: [String: Any]) -> OSStatus
}

public struct SystemKeychainItems: KeychainItems {
  public init() {}

  public func add(_ attributes: [String: Any]) -> OSStatus {
    SecItemAdd(attributes as CFDictionary, nil)
  }

  public func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
    SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
  }

  public func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
    SecItemCopyMatching(query as CFDictionary, &result)
  }

  public func delete(_ query: [String: Any]) -> OSStatus {
    SecItemDelete(query as CFDictionary)
  }
}

#if DEBUG
  public final class InMemoryKeychainItems: KeychainItems, @unchecked Sendable {
    private struct Key: Hashable {
      let service: String?
      let account: String?
      let accessGroup: String?

      init(_ query: [String: Any]) {
        service = query[kSecAttrService as String] as? String
        account = query[kSecAttrAccount as String] as? String
        accessGroup = query[kSecAttrAccessGroup as String] as? String
      }
    }

    private struct Item {
      var data: Data?
      var label: String?

      mutating func apply(_ attributes: [String: Any]) {
        data = attributes[kSecValueData as String] as? Data ?? data
        label = attributes[kSecAttrLabel as String] as? String ?? label
      }

      func matches(_ query: [String: Any]) -> Bool {
        guard let wanted = query[kSecAttrLabel as String] as? String else { return true }
        return wanted == label
      }
    }

    private let failure: OSStatus?
    private let lock = NSLock()
    private var items: [Key: Item] = [:]

    public init(failing failure: OSStatus? = nil) {
      self.failure = failure
    }

    public func add(_ attributes: [String: Any]) -> OSStatus {
      locked {
        let key = Key(attributes)
        guard items[key] == nil else { return errSecDuplicateItem }
        var item = Item()
        item.apply(attributes)
        items[key] = item
        return errSecSuccess
      }
    }

    public func update(_ query: [String: Any], to attributes: [String: Any]) -> OSStatus {
      locked {
        let key = Key(query)
        guard var item = items[key], item.matches(query) else { return errSecItemNotFound }
        item.apply(attributes)
        items[key] = item
        return errSecSuccess
      }
    }

    public func copyMatching(_ query: [String: Any], into result: inout CFTypeRef?) -> OSStatus {
      locked {
        guard let item = items[Key(query)], item.matches(query) else { return errSecItemNotFound }
        result = item.data as CFTypeRef?
        return errSecSuccess
      }
    }

    public func delete(_ query: [String: Any]) -> OSStatus {
      locked {
        let key = Key(query)
        guard let item = items[key], item.matches(query) else { return errSecItemNotFound }
        items[key] = nil
        return errSecSuccess
      }
    }

    private func locked(_ body: () -> OSStatus) -> OSStatus {
      lock.lock()
      defer { lock.unlock() }
      return failure ?? body()
    }
  }
#endif
