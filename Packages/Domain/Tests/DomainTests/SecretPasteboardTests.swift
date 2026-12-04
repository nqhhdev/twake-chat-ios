import Domain
import Foundation
import Testing

struct SecretPasteboardTests {
  @Test func aSecretStaysOnThisDeviceAndExpiresInOneMinute() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(
      SecretPasteboard.paste(for: "EsTm secret key", now: now)
        == SecretPaste(
          text: "EsTm secret key", localOnly: true,
          expirationDate: now.addingTimeInterval(SecretPasteboard.lifetime)))
    #expect(SecretPasteboard.lifetime == 60)
  }
}
