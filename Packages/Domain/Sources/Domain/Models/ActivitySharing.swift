import Foundation

public struct ReceiptPolicy: Equatable, Sendable {
  public let sendsPublicReceipts: Bool
  public let sendsTyping: Bool

  public init(sharesActivity: Bool?) {
    let shares = sharesActivity ?? false
    sendsPublicReceipts = shares
    sendsTyping = shares
  }
}

public enum ActivitySharing {
  public static let accountDataType = "app.twake.chat.privacy"
  public static let key = "share_read_receipts_and_typing"

  public static func shares(fromContent content: String?) -> Bool? {
    guard let object = object(content) else { return nil }
    return object[key] as? Bool ?? true
  }

  public static func content(sharing shares: Bool, merging existing: String?) -> String {
    var object = object(existing) ?? [:]
    object[key] = shares
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
    return data.map { String(decoding: $0, as: UTF8.self) } ?? "{\"\(key)\":\(shares)}"
  }

  public static func known(synced: Bool?, saved: Bool?) -> Bool? {
    switch synced {
    case false?: false
    case true?: saved == false ? nil : true
    case nil: saved
    }
  }

  private static func object(_ content: String?) -> [String: Any]? {
    guard let content else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any]
  }
}
