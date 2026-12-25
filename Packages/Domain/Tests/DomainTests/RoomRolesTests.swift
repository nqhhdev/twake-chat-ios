import Foundation
import Testing

@testable import Domain

struct RoomRolesTests {
  private static let twoPeople = #"""
    {"users": {"@me": 100, "@mod": 50}, "events": {"m.room.power_levels": 100}}
    """#

  private func roles(
    _ json: String = twoPeople,
    own: String = "@me",
    joined: Set<String> = ["@me", "@mod", "@ann"], creators: Set<String> = [],
    isEncrypted: Bool = false, isBroadcast: Bool = false
  ) throws -> RoomRoles {
    try #require(
      RoomRoles(
        content: object(json),
        context: .init(
          ownUserId: own, joined: joined, creators: creators, isEncrypted: isEncrypted,
          isBroadcastChannel: isBroadcast)))
  }

  private func object(_ json: String) throws -> [String: Any] {
    try #require(
      try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
  }

  private func change(_ target: RoomRolesChange.Target, _ from: Int64, _ to: Int64)
    -> RoomRolesChange
  {
    RoomRolesChange(target: target, from: from, to: to)
  }

  @Test func absentKeysHaveTheMatrixDefaults() throws {
    let roles = try roles("{}")

    #expect(roles.level(.sendMessages) == 0)
    #expect(roles.level(.invite) == 0)
    #expect(roles.level(.kick) == 50)
    #expect(roles.level(.roomName) == 50)
    #expect(roles.level(of: "@ann") == 0)
  }

  @Test func numbersWrittenAsTextAreRead() throws {
    let roles = try roles(#"{"users": {"@me": "100"}, "ban": "75"}"#)

    #expect(roles.ownLevel == 100)
    #expect(roles.level(.ban) == 75)
  }

  @Test(arguments: [
    #"{"users": {"@me": "high"}}"#, #"{"invite": true}"#, #"{"events": []}"#,
    #"{"kick": 1.5}"#,
  ])
  func contentThatCannotBeUnderstoodIsRefused(json: String) throws {
    let context = RoomRoles.Context(ownUserId: "@me", joined: [])

    #expect(RoomRoles(content: try object(json), context: context) == nil)
  }

  @Test func theLastPersonWhoCanChangeRolesCannotStepDown() throws {
    let roles = try roles()
    let demotion = change(.member("@me"), 100, 0)

    #expect(roles.problem(with: [demotion]) == .lastAdministrator)
    #expect(
      roles.problem(with: [demotion, change(.member("@ann"), 0, 100)]) == nil)
  }

  @Test func anAdministratorWhoLeftDoesNotCount() throws {
    let roles = try roles(
      #"""
      {"users": {"@me": 100, "@gone": 100}, "events": {"m.room.power_levels": 100}}
      """#)

    #expect(roles.problem(with: [change(.member("@me"), 100, 0)]) == .lastAdministrator)
  }

  @Test func nothingAboveOnesOwnLevelCanBeGivenOrChanged() throws {
    let roles = try roles(
      #"""
      {"users": {"@me": 60, "@boss": 100, "@peer": 60}, "ban": 100,
       "events": {"m.room.power_levels": 50}}
      """#
    )

    #expect(!roles.canChange(.member("@boss")))
    #expect(!roles.canChange(.member("@peer")))
    #expect(roles.canChange(.member("@me")))
    #expect(!roles.canChange(.action(.ban)))
    #expect(
      roles.problem(with: [change(.member("@ann"), 0, 100)]) == .aboveOwnLevel(.member("@ann")))
    #expect(
      roles.problem(with: [change(.action(.ban), 100, 50)]) == .aboveOwnLevel(.action(.ban)))
  }

  @Test func aMemberWithoutTheRightChangesNothing() throws {
    let roles = try roles(own: "@ann")

    #expect(!roles.canChangeRoles)
    #expect(roles.problem(with: [change(.action(.invite), 0, 50)]) == .notAllowed)
  }

  @Test func aCreatorIsUnlimitedAndCannotBeEdited() throws {
    let roles = try roles(
      #"{"users": {"@me": 100}, "events": {"m.room.power_levels": 100}}"#, creators: ["@ann"])

    #expect(roles.level(of: "@ann") == RoomRoles.creatorLevel)
    #expect(!roles.canChange(.member("@ann")))
    #expect(roles.problem(with: [change(.member("@me"), 100, 0)]) == nil)
  }

  @Test func aChangeSomeoneElseMadeMeanwhileIsNotOverwritten() throws {
    let roles = try roles(#"{"users": {"@me": 100}, "invite": 50, "kick": 100}"#)
    let invite = change(.action(.invite), 0, 100)
    let ban = change(.action(.ban), 50, 100)
    let done = change(.action(.kick), 50, 100)

    let result = roles.rebase([invite, ban, done])

    #expect(result.pending == [ban])
    #expect(result.conflicts == [change(.action(.invite), 50, 100)])
  }

  @Test func theMessageLevelIsThatOfTheRoomsEventType() throws {
    let json = #"{"events": {"m.room.encrypted": 50}}"#

    #expect(try roles(json, isEncrypted: true).level(.sendMessages) == 50)
    #expect(try roles(json).level(.sendMessages) == 0)
  }

  @Test func aBroadcastChannelDoesNotOfferWhoSends() throws {
    #expect(try !roles(isBroadcast: true).offeredActions.contains(.sendMessages))
    #expect(try roles(#"{"events_default": 50}"#).offeredActions.contains(.sendMessages))
  }

  @Test func onlyTheChangedKeysAreWritten() throws {
    let content = try object(
      #"""
      {"users": {"@me": "100", "@mod": 50},
       "events": {"m.room.name": 80, "m.room.encrypted": 0, "x.custom": "7"},
       "notifications": {"room": 20}, "kick": "60"}
      """#
    )

    let patched = RoomRoles.patching(
      content,
      with: [
        change(.member("@mod"), 50, 0), change(.member("@ann"), 0, 50),
        change(.action(.sendMessages), 0, 50), change(.action(.calls), 50, 0),
      ], usersDefault: 0)

    let expected = try object(
      #"""
      {"users": {"@me": "100", "@ann": 50},
       "events": {"m.room.name": 80, "m.room.encrypted": 50,
                  "org.matrix.msc3401.call.member": 0, "x.custom": "7"},
       "events_default": 50, "notifications": {"room": 20}, "kick": "60"}
      """#
    )
    #expect(patched as NSDictionary == expected as NSDictionary)
  }

  @Test(arguments: [
    (PermissionAction.invite, "invite"), (.kick, "kick"), (.ban, "ban"), (.redact, "redact"),
  ])
  func aThresholdActionIsATopLevelKey(action: PermissionAction, key: String) {
    let patched = RoomRoles.patching([:], with: [change(.action(action), 0, 100)], usersDefault: 0)

    #expect(patched as NSDictionary == [key: 100] as NSDictionary)
  }

  @Test(arguments: [
    (PermissionAction.roomName, "m.room.name"), (.roomAvatar, "m.room.avatar"),
    (.roomTopic, "m.room.topic"), (.pin, "m.room.pinned_events"),
    (.calls, "org.matrix.msc3401.call.member"),
  ])
  func aStateActionIsAnEventLevel(action: PermissionAction, type: String) {
    let patched = RoomRoles.patching([:], with: [change(.action(action), 0, 100)], usersDefault: 0)

    #expect(patched as NSDictionary == ["events": [type: 100]] as NSDictionary)
  }
}
