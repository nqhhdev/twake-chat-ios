import Domain
import Foundation
import Testing

@testable import MatrixData

struct PublicGroupsTests {
  private func parsed(_ wellKnown: String) -> ServerCapabilities.PublicGroups {
    ServerCapabilitiesParser.capabilities(
      wellKnown: Data(wellKnown.utf8), versions: nil, serverName: "example.org",
      homeserver: nil, build: BuildServices()
    ).twakeChat.publicGroups
  }

  @Test(arguments: [
    "{}", "not json", #"{"app.twake.chat":{}}"#, #"{"app.twake.chat":{"public_groups":true}}"#,
    #"{"app.twake.chat":{"public_groups":{"enabled":"yes"}}}"#,
    #"{"app.twake.chat":{"public_groups":{"enabled":false}}}"#,
  ])
  func publicGroupsAreOffUnlessTheServerSaysOtherwise(_ wellKnown: String) {
    #expect(!parsed(wellKnown).isEnabled)
  }

  @Test func theServerFlagsAreRead() {
    let both = parsed(#"{"app.twake.chat":{"public_groups":{"enabled":true,"server_acl":true}}}"#)
    #expect(both == ServerCapabilities.PublicGroups(isEnabled: true, serverACL: true))
    let enabled = parsed(#"{"app.twake.chat":{"public_groups":{"enabled":true}}}"#)
    #expect(enabled == ServerCapabilities.PublicGroups(isEnabled: true, serverACL: false))
  }

  private func body(isEnabled: Bool, serverACL: Bool) -> [String: Any]? {
    PeopleProxy.publicGroupBody(
      name: " Team ", inviting: ["@a:example.org"],
      publicGroups: ServerCapabilities.PublicGroups(isEnabled: isEnabled, serverACL: serverACL))
  }

  @Test(arguments: [true, false])
  func aPublicGroupIsListedUnencryptedAndFederatesOnlyWithServerACL(_ serverACL: Bool) {
    let body = body(isEnabled: true, serverACL: serverACL)

    #expect(body?["name"] as? String == "Team")
    #expect(body?["preset"] as? String == "public_chat")
    #expect(body?["visibility"] as? String == "public")
    #expect(body?["invite"] as? [String] == ["@a:example.org"])
    #expect(body?["initial_state"] == nil)
    let federate = (body?["creation_content"] as? [String: Bool])?["m.federate"]
    #expect(federate == (serverACL ? nil : false))
  }

  @Test func noPublicGroupIsAskedForWhenTheServerHasTheFlagOff() {
    #expect(body(isEnabled: false, serverACL: true) == nil)
  }

  @Test func onlyARoomKnownToBeUnencryptedCanBeListed() {
    #expect(RoomDetailsProxy.allowsListing(.notEncrypted))
    #expect(!RoomDetailsProxy.allowsListing(.encrypted))
    #expect(!RoomDetailsProxy.allowsListing(.unknown))
  }

  @Test func anUnreadableVisibilityIsUnknown() {
    #expect(RoomDetailsProxy.listing(.public) == .listed)
    #expect(RoomDetailsProxy.listing(.private) == .unlisted)
    #expect(RoomDetailsProxy.listing(.custom(value: "other")) == .unknown)
    #expect(RoomDetailsProxy.listing(nil) == .unknown)
  }
}

private final class FakeAddressHost: RoomAddressHost, @unchecked Sendable {
  struct Refused: Error {}

  var current = RoomAddresses()
  var directory: [String: String] = [:]
  var refusesCanonical = false

  func addresses() async throws -> RoomAddresses { current }

  func owner(of alias: String) async throws -> String? { directory[alias] }

  func publish(_ alias: String) async throws -> Bool {
    guard directory[alias] == nil else { return false }
    directory[alias] = "!room"
    return true
  }

  func unpublish(_ alias: String) async throws -> Bool {
    directory.removeValue(forKey: alias) != nil
  }

  func setCanonical(_ alias: String?, alternatives: [String]) async throws {
    if refusesCanonical { throw Refused() }
    current = RoomAddresses(canonical: alias, alternatives: alternatives)
  }
}

struct RoomAddressChangeTests {
  private let host = FakeAddressHost()

  private var change: RoomAddressChange {
    RoomAddressChange(host: host, roomId: "!room", serverName: "example.org")
  }

  @Test func aNewAddressReplacesTheOldOneAndKeepsTheOtherAliases() async throws {
    host.current = RoomAddresses(
      canonical: "#old:example.org", alternatives: ["#other:example.org"])
    host.directory = ["#old:example.org": "!room", "#other:example.org": "!room"]

    try await change.set("#new:example.org")

    #expect(
      host.current
        == RoomAddresses(canonical: "#new:example.org", alternatives: ["#other:example.org"]))
    #expect(Set(host.directory.keys) == ["#new:example.org", "#other:example.org"])
  }

  @Test func anAddressOfAnotherServerIsKeptAsAnAlternative() async throws {
    host.current = RoomAddresses(canonical: "#old:elsewhere.org")

    try await change.set("#new:example.org")

    #expect(host.current.alternatives == ["#old:elsewhere.org"])
  }

  @Test func aTakenAddressIsRefusedAndNothingChanges() async {
    host.directory = ["#new:example.org": "!another"]

    await #expect(throws: RoomDetailsError.addressTaken) {
      try await change.set("#new:example.org")
    }
    #expect(host.current == RoomAddresses())
    #expect(host.directory == ["#new:example.org": "!another"])
  }

  @Test func aRefusedCanonicalAliasRemovesTheAliasJustMade() async {
    host.refusesCanonical = true

    await #expect(throws: RoomDetailsError.requestFailed) {
      try await change.set("#new:example.org")
    }
    #expect(host.directory.isEmpty)
  }

  @Test func anAliasAlreadyPointingHereIsFinishedOnTheNextTry() async throws {
    host.directory = ["#new:example.org": "!room"]

    try await change.set("#new:example.org")

    #expect(host.current.canonical == "#new:example.org")
  }

  @Test func removingTheAddressDropsItFromTheDirectoryAndKeepsTheOthers() async throws {
    host.current = RoomAddresses(
      canonical: "#old:example.org", alternatives: ["#other:example.org"])
    host.directory = ["#old:example.org": "!room", "#other:example.org": "!room"]

    try await change.remove()

    #expect(host.current == RoomAddresses(alternatives: ["#other:example.org"]))
    #expect(Set(host.directory.keys) == ["#other:example.org"])
  }

  @Test func aRemovalTheRoomRefusesPutsTheAliasBack() async {
    host.current = RoomAddresses(canonical: "#old:example.org")
    host.directory = ["#old:example.org": "!room"]
    host.refusesCanonical = true

    await #expect(throws: RoomDetailsError.requestFailed) { try await change.remove() }
    #expect(host.directory == ["#old:example.org": "!room"])
  }
}
