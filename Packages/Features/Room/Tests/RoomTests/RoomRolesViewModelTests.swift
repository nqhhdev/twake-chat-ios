import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomRolesViewModelTests {
  private let members = [
    RoomMember(id: "@me", displayName: "Me", membership: .joined, isOwn: true),
    RoomMember(id: "@mod", displayName: "Mod", membership: .joined),
    RoomMember(id: "@ann", displayName: "Ann", membership: .joined),
  ]

  private func roles(
    own: String = "@me", users: [String: Any] = ["@me": 100, "@mod": 50],
    other: [String: Any] = [:]
  ) throws -> RoomRoles {
    var content = other
    var events: [String: Any] = ["m.room.power_levels": 100]
    events.merge(other["events"] as? [String: Any] ?? [:]) { _, new in new }
    content["events"] = events
    content["users"] = users
    return try #require(
      RoomRoles(content: content, context: .init(ownUserId: own, joined: ["@me", "@mod", "@ann"])))
  }

  private func model(_ repository: FakeRoomDetailsRepository, roles: RoomRoles) async
    -> RoomRolesViewModel
  {
    repository.currentRoles = roles
    let viewModel = RoomRolesViewModel(repository: repository, roomId: "!room", members: members)
    await viewModel.load()
    return viewModel
  }

  @Test func aMemberSeesTheRolesReadOnly() async throws {
    let repository = FakeRoomDetailsRepository()
    let viewModel = await model(repository, roles: try roles(own: "@ann"))

    viewModel.set(100, for: .action(.invite))

    #expect(!viewModel.canEdit)
    #expect(viewModel.changes.isEmpty)
    #expect(viewModel.administrators.map(\.id) == ["@me"])
    #expect(viewModel.moderators.map(\.id) == ["@mod"])
  }

  @Test func onlyWhatChangedIsSavedInOneCall() async throws {
    let repository = FakeRoomDetailsRepository()
    let viewModel = await model(repository, roles: try roles())

    viewModel.set(50, for: .action(.invite))
    viewModel.set(50, for: .action(.kick))
    viewModel.set(50, for: .member("@ann"))
    await viewModel.save()

    #expect(
      repository.appliedRoles == [
        [
          RoomRolesChange(target: .action(.invite), from: 0, to: 50),
          RoomRolesChange(target: .member("@ann"), from: 0, to: 50),
        ]
      ])
    #expect(viewModel.changes.isEmpty)
    #expect(viewModel.level(.action(.invite)) == 50)
  }

  @Test func aFailedSaveKeepsTheDraftAndSaysWhy() async throws {
    let repository = FakeRoomDetailsRepository()
    repository.rolesError = .refused
    let viewModel = await model(repository, roles: try roles())

    viewModel.set(50, for: .action(.invite))
    await viewModel.save()

    #expect(viewModel.level(.action(.invite)) == 50)
    #expect(viewModel.errorMessage == RoomRolesViewModel.message(for: .refused))
  }

  @Test func theLastAdministratorCannotStepDown() async throws {
    let viewModel = await model(FakeRoomDetailsRepository(), roles: try roles())

    viewModel.demote("@me", to: 0)
    viewModel.confirmSelfDemotion(0)

    #expect(viewModel.changes.isEmpty)
    #expect(viewModel.errorMessage == RoomRolesViewModel.message(for: .lastAdministrator))
  }

  @Test func steppingDownAsksFirst() async throws {
    let viewModel = await model(
      FakeRoomDetailsRepository(), roles: try roles(users: ["@me": 100, "@ann": 100]))

    viewModel.demote("@me", to: 50)

    #expect(viewModel.selfDemotionLevel == 50)
    #expect(viewModel.changes.isEmpty)

    viewModel.confirmSelfDemotion(50)

    #expect(viewModel.changes.map(\.to) == [50])
  }

  @Test func aCustomLevelIsShownAndKept() async throws {
    let repository = FakeRoomDetailsRepository()
    let viewModel = await model(
      repository,
      roles: try roles(users: ["@me": 100, "@mod": 80], other: ["events": ["m.room.name": 80]]))

    #expect(viewModel.moderators.map(\.level) == [80])
    #expect(viewModel.options(for: .action(.roomName)) == [0, 50, 80, 100])

    viewModel.set(50, for: .action(.invite))
    await viewModel.save()

    #expect(repository.appliedRoles.first?.map(\.target) == [.action(.invite)])
  }

  @Test func theChoicesStopAtOnesOwnLevel() async throws {
    let viewModel = await model(
      FakeRoomDetailsRepository(),
      roles: try roles(users: ["@me": 50], other: ["events": ["m.room.power_levels": 50]]))

    #expect(viewModel.options(for: .action(.invite)) == [0, 50])
    #expect(viewModel.candidates(for: 100).isEmpty)
    #expect(viewModel.candidates(for: 50).map(\.id) == ["@mod", "@ann"])
  }

  @Test func resetLeavesMembersAloneAndNamesWhatItCannotChange() async throws {
    let viewModel = await model(
      FakeRoomDetailsRepository(),
      roles: try roles(
        users: ["@me": 50, "@mod": 50],
        other: ["invite": 50, "events": ["m.room.power_levels": 50]]))

    let plan = viewModel.resetPlan()
    viewModel.reset()

    #expect(plan.skipped == [.roomName, .roomAvatar, .roomTopic])
    #expect(viewModel.changes.map(\.target) == [.action(.invite), .action(.calls)])
  }

  @Test func aRowChangedMeanwhileAsks() async throws {
    let repository = FakeRoomDetailsRepository()
    let viewModel = await model(repository, roles: try roles())
    repository.changedMeanwhile = (
      try roles(other: ["invite": 100]),
      [RoomRolesChange(target: .action(.invite), from: 100, to: 50)]
    )

    viewModel.set(50, for: .action(.invite))
    await viewModel.save()

    #expect(viewModel.conflicts.count == 1)
    #expect(!viewModel.canSave)

    viewModel.keepTheirs()

    #expect(viewModel.level(.action(.invite)) == 100)
    #expect(viewModel.changes.isEmpty)
  }

  @Test func keepingMineDropsAMemberWhoIsNowAtMyLevelAndSavesTheRest() async throws {
    let repository = FakeRoomDetailsRepository()
    let viewModel = await model(repository, roles: try roles())
    repository.changedMeanwhile = (
      try roles(users: ["@me": 100, "@ann": 100]),
      [RoomRolesChange(target: .member("@ann"), from: 100, to: 50)]
    )
    viewModel.set(50, for: .member("@ann"))
    viewModel.set(50, for: .action(.invite))
    await viewModel.save()
    repository.changedMeanwhile = nil
    repository.currentRoles = try roles(users: ["@me": 100, "@ann": 100])

    await viewModel.keepMine()

    #expect(repository.appliedRoles.last?.map(\.target) == [.action(.invite)])
    #expect(viewModel.changes.isEmpty)
    #expect(viewModel.errorMessage?.contains("Ann") == true)
  }

  @Test func aRejectedSaveLoadsTheRolesAgainAndKeepsTheDraft() async throws {
    let repository = FakeRoomDetailsRepository()
    repository.rolesError = .refused
    let viewModel = await model(repository, roles: try roles())
    repository.rolesAfterRejection = try roles(other: ["ban": 100])

    viewModel.set(50, for: .action(.invite))
    await viewModel.save()

    #expect(viewModel.level(.action(.ban)) == 100)
    #expect(viewModel.level(.action(.invite)) == 50)
    #expect(viewModel.canSave)
  }

  @Test func aRejectedSaveAsksAboutARowThatChangedMeanwhile() async throws {
    let repository = FakeRoomDetailsRepository()
    repository.rolesError = .refused
    let viewModel = await model(repository, roles: try roles())
    repository.rolesAfterRejection = try roles(other: ["invite": 100])

    viewModel.set(50, for: .action(.invite))
    await viewModel.save()

    #expect(viewModel.conflicts.map(\.from) == [100])
    #expect(!viewModel.canSave)
  }

  @Test func theFooterSaysWhatRaisingTheSendingLevelDoes() async throws {
    let viewModel = await model(
      FakeRoomDetailsRepository(), roles: try roles(other: ["events": ["m.reaction": 0]]))

    viewModel.set(50, for: .action(.sendMessages))

    #expect(
      viewModel.sendingNotes == [
        localized("People below this role cannot send messages."),
        localized("They can still react."),
        localized("They cannot delete their own messages."),
      ])
  }
}
