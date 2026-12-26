import DesignSystem
import XCTest

final class ForwardFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testForwardToTwoChatsAndBothShowIt() async throws {
    let alice = try await E2ERest.alice()
    let marker = Self.marker()
    let targets = ["Forward A \(marker)", "Forward B \(marker)"]
    for name in targets { _ = try await alice.createRoom(name: name) }
    let text = "forwarded \(marker)"

    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: "E2E Chat")
    typeInto(composer(app), text, "Composer")
    app.buttons[A11yIdentifiers.room.send].tap()
    openActions(app, on: text)
    let forward = app.buttons[A11yIdentifiers.room.action("forward")]
    for _ in 0..<3 where !forward.waitForExistence(timeout: 2) {
      app.buttons[A11yIdentifiers.room.action("more")].tap()
    }
    tapWhenReady(forward, "Forward action")

    typeInto(app.searchFields.firstMatch, marker, "Search chats")
    for name in targets { tapWhenReady(app.buttons[name].firstMatch, name) }
    tapWhenReady(app.buttons["Send (2)"], "Send to two chats")
    waitUntilGone(app.navigationBars["Forward to"], "The sheet closes")

    for name in targets {
      goBackToChatList(app)
      openRoom(app, named: name)
      XCTAssertTrue(
        message(app, containing: text).waitForExistence(timeout: Self.timeout), "In \(name)")
    }
    try await alice.logout()
  }
}
