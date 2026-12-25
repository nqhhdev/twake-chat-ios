import DesignSystem
import XCTest

final class UnreadFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testThirtyUnreadMessagesOpenAtTheDivider() async throws {
    let alice = try await E2ERest.alice()
    let peer = try await E2ERest.peer()
    let marker = Self.marker()
    let name = "Unread \(marker)"
    let room = try await alice.createRoom(name: name)
    try await alice.invite(E2EConfig.peerId, to: room)
    try await peer.join(room)
    let read = try await peer.sendForEventId("\(marker) read", in: room)
    try await alice.markRead(read, in: room)
    for number in 1...30 {
      try await peer.send("\(marker) unread \(number)", in: room)
    }

    let app = E2EApp.launch()
    signIn(app)
    openRoom(app, named: name)

    let divider = element(app, A11yIdentifiers.room.unreadDivider)
    XCTAssertTrue(divider.waitForExistence(timeout: Self.timeout), "Divider")
    XCTAssertTrue(divider.isHittable, "Divider on screen")
    XCTAssertLessThan(divider.frame.midY, app.frame.height / 3, "Divider near the top")
    XCTAssertTrue(app.staticTexts["\(marker) unread 1"].firstMatch.isHittable, "First unread")
    try await alice.logout()
    try await peer.logout()
  }
}
