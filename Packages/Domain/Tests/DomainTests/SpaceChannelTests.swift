import Foundation
import Testing

@testable import Domain

struct SpaceChannelTests {
  private actor Host: SpaceChannelHost {
    nonisolated let userId: String
    var version = "10"
    var links: [ChildLink] = [.listed]
    var removable = true
    var left = false
    private(set) var created: [String] = []
    private(set) var listed: [String] = []
    private(set) var discarded: [String] = []

    init(userId: String = "@ann:example.org") { self.userId = userId }

    func set(version: String) { self.version = version }
    func set(links: [ChildLink]) { self.links = links }
    func set(removable: Bool) { self.removable = removable }
    func set(left: Bool) { self.left = left }

    func defaultRoomVersion() async throws(SpacesError) -> String { version }
    func createRoom(named name: String, in spaceId: String) async throws(SpacesError) -> String {
      created.append(name)
      return "!room\(created.count)"
    }
    func list(_ roomId: String, in spaceId: String) async -> ChildLink {
      listed.append(roomId)
      return links.count > 1 ? links.removeFirst() : links[0]
    }
    func hasLeft(_ roomId: String) async -> Bool { left }
    func discard(_ roomId: String) async -> Bool {
      discarded.append(roomId)
      return removable
    }
  }

  private func failure(_ creator: SpaceChannelCreator, _ host: Host, name: String = "Design") async
    -> SpacesError?
  {
    do {
      _ = try await creator.create(named: name, in: "!space:example.org", host: host)
      return nil
    } catch {
      return error
    }
  }

  @Test func theRequestNamesTheSpaceInTheParentAndTheRestrictedRuleAndStaysPrivate() throws {
    let body = NewChannel(name: "Design", spaceId: "!space:other.org")
      .createRoomBody(ownServer: "example.org")
    #expect(body["preset"] as? String == "private_chat")
    #expect(body["visibility"] as? String == "private")
    let state = try #require(body["initial_state"] as? [[String: Any]])
    #expect(
      state.compactMap { $0["type"] as? String }
        == [
          "m.room.encryption", "m.space.parent", "m.room.join_rules", "m.room.history_visibility",
        ])
    let history = try #require(state[3]["content"] as? [String: String])
    #expect(history == ["history_visibility": "joined"])
    let parent = try #require(state[1]["content"] as? [String: Any])
    #expect(state[1]["state_key"] as? String == "!space:other.org")
    #expect(parent["canonical"] as? Bool == true)
    #expect(parent["via"] as? [String] == ["other.org", "example.org"])
    let rules = try #require(state[2]["content"] as? [String: Any])
    #expect(rules["join_rule"] as? String == "restricted")
    let allow = try #require(rules["allow"] as? [[String: String]])
    #expect(allow == [["type": "m.room_membership", "room_id": "!space:other.org"]])
  }

  @Test func aListedChannelIsReturned() async throws {
    let host = Host()
    let roomId = try await SpaceChannelCreator()
      .create(named: " Design ", in: "!space:example.org", host: host)
    #expect(roomId == "!room1")
    #expect(await host.created == ["Design"])
    #expect(await host.discarded.isEmpty)
  }

  @Test(arguments: ["1", "7", "org.example.unstable"])
  func aServerWithoutRestrictedRoomsMakesNoRoom(version: String) async {
    let host = Host()
    await host.set(version: version)
    #expect(await failure(SpaceChannelCreator(), host) == .unsupportedRoomVersion)
    #expect(await host.created.isEmpty)
  }

  @Test func aRefusedChildIsDiscarded() async {
    let host = Host()
    await host.set(links: [.refused])
    #expect(await failure(SpaceChannelCreator(), host) == .refused)
    #expect(await host.discarded == ["!room1"])
  }

  @Test func aRefusedChildThatCannotBeRemovedIsSaid() async {
    let host = Host()
    await host.set(links: [.refused])
    await host.set(removable: false)
    #expect(await failure(SpaceChannelCreator(), host) == .refusedButKept)
  }

  @Test func aRetryAfterALostLinkMakesNoSecondRoom() async throws {
    let host = Host()
    await host.set(links: [.failed, .listed])
    let creator = SpaceChannelCreator()
    #expect(await failure(creator, host) == .notListed)
    let roomId = try await creator.create(named: "Design", in: "!space:example.org", host: host)
    #expect(roomId == "!room1")
    #expect(await host.created == ["Design"])
    #expect(await host.listed == ["!room1", "!room1"])
    #expect(await host.discarded.isEmpty)
  }

  @Test func aPendingRoomTheUserLeftIsNotReused() async {
    let host = Host()
    await host.set(links: [.failed])
    let creator = SpaceChannelCreator()
    _ = await failure(creator, host)
    await host.set(left: true)
    _ = await failure(creator, host)
    #expect(await host.created.count == 2)
  }

  @Test func anotherAccountNeverGetsThePendingRoom() async {
    let creator = SpaceChannelCreator()
    let ann = Host()
    await ann.set(links: [.failed])
    _ = await failure(creator, ann)
    let bob = Host(userId: "@bob:example.org")
    _ = await failure(creator, bob)
    #expect(await bob.created == ["Design"])
  }

  @Test func forgettingDropsThePendingRooms() async {
    let creator = SpaceChannelCreator()
    let host = Host()
    await host.set(links: [.failed])
    _ = await failure(creator, host)
    await creator.forget()
    _ = await failure(creator, host)
    #expect(await host.created.count == 2)
  }

  @Test func onlyRestrictedRulesAreOpenToSpaces() {
    #expect(SpaceAccess.isOpenToSpaces(["join_rule": "restricted"]))
    #expect(SpaceAccess.isOpenToSpaces(["join_rule": "knock_restricted"]))
    for rule in ["invite", "knock", "public", "private"] {
      #expect(!SpaceAccess.isOpenToSpaces(["join_rule": rule]))
    }
    #expect(!SpaceAccess.isOpenToSpaces([:]))
  }

  private func rules(_ current: [String: Any]) -> [String: Any]? {
    SpaceAccess.joinRules(allowing: "!space", current: current)
  }

  private func allowed(_ content: [String: Any]?) -> [String] {
    (content?["allow"] as? [[String: Any]] ?? []).compactMap { $0["room_id"] as? String }
  }

  @Test func inviteOnlyAndKnockRoomsAllowTheSpace() {
    for current in [[:], ["join_rule": "invite"]] as [[String: Any]] {
      #expect(rules(current)?["join_rule"] as? String == "restricted")
      #expect(allowed(rules(current)) == ["!space"])
    }
    #expect(rules(["join_rule": "knock"])?["join_rule"] as? String == "knock_restricted")
  }

  @Test(arguments: ["restricted", "knock_restricted"])
  func otherAllowRulesAreKept(rule: String) {
    let changed = rules([
      "join_rule": rule,
      "allow": [
        ["type": "m.room_membership", "room_id": "!other"], ["type": "org.example.rule"],
      ],
    ])
    #expect(changed?["join_rule"] as? String == rule)
    #expect((changed?["allow"] as? [[String: Any]])?.count == 3)
    #expect(allowed(changed) == ["!other", "!space"])
  }

  @Test func publicPrivateAndAlreadyAllowingRoomsGetNoChange() {
    #expect(rules(["join_rule": "public"]) == nil)
    #expect(rules(["join_rule": "private"]) == nil)
    #expect(
      rules([
        "join_rule": "restricted",
        "allow": [["type": "m.room_membership", "room_id": "!space"]],
      ]) == nil)
  }

  @Test func knockRestrictedNeedsANewerRoomThanRestricted() {
    #expect(SpaceAccess.supports(["join_rule": "restricted"], roomVersion: "8"))
    #expect(!SpaceAccess.supports(["join_rule": "restricted"], roomVersion: "7"))
    #expect(!SpaceAccess.supports(["join_rule": "knock_restricted"], roomVersion: "9"))
    #expect(SpaceAccess.supports(["join_rule": "knock_restricted"], roomVersion: "10"))
  }
}
