import Testing

@testable import Domain

struct RoomAddressTests {
  @Test(arguments: ["team", "team-2", "a.b_c"])
  func aPlainLocalPartIsValid(_ localPart: String) {
    #expect(RoomAddress.isValid(localPart: localPart, serverName: "example.org"))
  }

  @Test(arguments: ["", "Team", "my team", "#team", "team:example.org", "équipe"])
  func otherCharactersAreRefused(_ localPart: String) {
    #expect(!RoomAddress.isValid(localPart: localPart, serverName: "example.org"))
  }

  @Test func theWholeAliasMustFitInItsByteLimit() {
    let longest = String(repeating: "a", count: RoomAddress.byteLimit - "#:example.org".count)
    #expect(RoomAddress.isValid(localPart: longest, serverName: "example.org"))
    #expect(!RoomAddress.isValid(localPart: longest + "a", serverName: "example.org"))
  }

  @Test func theLocalPartOfAnAlias() {
    #expect(RoomAddress.localPart(of: "#team:example.org:8448") == "team")
    #expect(RoomAddress.localPart(of: "team") == nil)
  }
}
