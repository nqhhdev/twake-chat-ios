import Domain
import Foundation
import Testing

struct SecretPasteboardTests {
  private final class Board: SecretPasteboardWriting, @unchecked Sendable {
    var pastes: [SecretPaste] = []
    func write(_ paste: SecretPaste) { pastes.append(paste) }
  }

  @Test func aSecretStaysOnThisDeviceAndExpiresInOneMinute() {
    let board = Board()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    SecretPasteboard.copy("EsTm secret key", now: now, to: board)
    #expect(
      board.pastes == [
        SecretPaste(
          text: "EsTm secret key", localOnly: true,
          expirationDate: now.addingTimeInterval(SecretPasteboard.lifetime))
      ])
    #expect(SecretPasteboard.lifetime == 60)
  }
}
