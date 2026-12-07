import DesignSystem
import XCTest

final class EncryptionFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testAMessageSentAndAnswerReceivedInAnEncryptedRoomDecrypt() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["E2E_CRYPTO_PEER"] == "1",
      "Needs the crypto peer that scripts/e2e.sh test starts")
    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: "E2E Encrypted")

    let marker = Self.marker()
    let field = composer(app)
    field.tap()
    field.typeText("e2ee ping \(marker)")
    app.buttons[A11yIdentifiers.room.send].tap()
    XCTAssertTrue(
      message(app, containing: "e2ee ping \(marker)").waitForExistence(timeout: Self.timeout),
      "Sent")

    XCTAssertTrue(
      message(app, containing: "e2ee pong \(marker)").waitForExistence(timeout: 120),
      "The peer decrypted the message and its encrypted answer decrypted here")
  }
}
