import XCTest

final class UnreadFlowTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testThirtyUnreadMessagesOpenAtTheDividerAndThePillGoesAway() async throws {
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

    let divider = app.descendants(matching: .any)["New messages"].firstMatch
    XCTAssertTrue(divider.waitForExistence(timeout: Self.timeout), "Divider")
    XCTAssertTrue(divider.isHittable, "Divider on screen")
    XCTAssertLessThan(divider.frame.midY, app.frame.height / 3, "Divider near the top")
    XCTAssertTrue(message(app, containing: "\(marker) unread 1").isHittable, "First unread")
    waitUntilGone(app.buttons["30 new messages"], "The pill goes away")
    try await alice.logout()
    try await peer.logout()
  }
}
