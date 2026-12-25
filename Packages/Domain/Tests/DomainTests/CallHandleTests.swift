import Domain
import Testing

@Suite struct CallHandleTests {
  @Test(arguments: [
    ("@alice:example.org", "!room:example.org"),
    ("@a/b:example.org", "!x/y%2F:example.org:8448"),
    ("@100%:example.org", "!31hneApxJ_1o-63DmFrpeqnkFfWppnzWso1JvH3ogLM"),
  ])
  func aHandleComesBackAsItWasWritten(userId: String, roomId: String) throws {
    let handle = try #require(CallHandle(userId: userId, roomId: roomId))
    #expect(CallHandle(handle.value) == handle)
  }

  @Test func theHandleNamesTheAccountAndTheRoom() {
    #expect(CallHandle(userId: "@a:x", roomId: "!r:x")?.value == "twake:@a:x/!r:x")
    #expect(
      CallHandle(userId: "@a:x", roomId: "!r:x")?.value
        != CallHandle(userId: "@b:x", roomId: "!r:x")?.value)
  }

  @Test(arguments: [
    "", "!room:a", "@a:x", "twake:", "twake:@a:x", "twake:@a:x/", "twake:/!r:x",
    "twake:@a:x/!r:x/", "twake:@a:x/!r:x/more", "other:@a:x/!r:x", "TWAKE:@a:x/!r:x",
    "twake:a:x/!r:x", "twake:@a/!r:x", "twake:@:x/!r:x", "twake:@a:/!r:x", "twake:@a:x/r:x",
    "twake:@a:x/!", "twake:@a:x/#alias:x", "twake:@a :x/!r:x", "twake:@a:x/!r:x\n",
    "twake:@a:x/!r\u{0}:x", "twake:@a%2f:x/!r:x", "twake:@a%:x/!r:x", "twake:@a%41:x/!r:x",
    "twake:@a:x/!" + String(repeating: "r", count: 255),
  ])
  func anythingMalformedIsRefused(value: String) {
    #expect(CallHandle(value) == nil)
  }
}
