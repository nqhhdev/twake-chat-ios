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

public protocol SecretPasteboardWriting: Sendable {
  func write(_ paste: SecretPaste)
}

public enum SecretPasteboard {
  public static let lifetime: TimeInterval = 60

  public static func paste(for secret: String, now: Date) -> SecretPaste {
    SecretPaste(
      text: secret, localOnly: true, expirationDate: now.addingTimeInterval(lifetime))
  }

  public static func copy(_ secret: String, now: Date, to writer: any SecretPasteboardWriting) {
    writer.write(paste(for: secret, now: now))
  }
}
