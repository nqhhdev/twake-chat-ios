import Foundation

public struct SecretPaste: Equatable, Sendable {
  public var text: String
  public var localOnly: Bool
  public var expirationDate: Date

  public init(text: String, localOnly: Bool, expirationDate: Date) {
    self.text = text
    self.localOnly = localOnly
    self.expirationDate = expirationDate
  }
}

public enum SecretPasteboard {
  public static let lifetime: TimeInterval = 60

  public static func paste(for secret: String, now: Date) -> SecretPaste {
    SecretPaste(
      text: secret, localOnly: true, expirationDate: now.addingTimeInterval(lifetime))
  }
}
