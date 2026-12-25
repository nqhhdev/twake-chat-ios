import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct MemberReloadTests {
  private let repository = FakeRoomDetailsRepository()
  private let clock = TestClock()
  private let alice = RoomMember(
    id: "@alice:example.org", displayName: "Alice", membership: .joined)
  private let bob = RoomMember(id: "@bob:example.org", displayName: "Bob", membership: .joined)

  private func openDetails() async -> RoomDetailsViewModel {
    repository.detailsResult = .success(
      RoomDetails(
        id: "!r:example.org", name: "Team", topic: nil, alias: nil, isDirect: false,
        isEncrypted: true, isPublic: false, joinedMemberCount: 1))
    repository.members = [alice]
    let viewModel = RoomDetailsViewModel(
      roomId: "!r:example.org", repository: repository, onLeft: {})
    await viewModel.load()
    return viewModel
  }

  private func until(_ condition: () -> Bool) async {
    while !condition(), !Task.isCancelled { await Task.yield() }
  }

  private func report(_ changes: [RoomChange], to viewModel: RoomDetailsViewModel) async {
    viewModel.reloadClock = clock
    let following = Task { await viewModel.followChanges() }
    for change in changes { repository.roomChanges.continuation.yield(change) }
    await until { repository.changeReads > changes.count }
    repository.roomChanges.continuation.finish()
    var isDone = false
    let done = Task {
      await following.value
      isDone = true
    }
    await until {
      clock.advance(by: .seconds(1))
      return isDone
    }
    await done.value
  }

  private func openComposer(query: String) async -> RoomViewModel {
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository(), details: repository)
    viewModel.reloadClock = clock
    viewModel.draft = query
    await viewModel.loadMembersIfNeeded()
    return viewModel
  }

  @Test func otherRoomChangesDoNotReloadTheMembers() async {
    let viewModel = await openDetails()
    await report(Array(repeating: .info, count: 50), to: viewModel)
    #expect(repository.membersCalls == 1)
    #expect(repository.membersNoSyncCalls == 0)
    #expect(repository.detailsCalls > 1)
  }

  private func soon(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    return condition()
  }

  private func end(_ following: Task<Void, Never>) async {
    repository.roomChanges.continuation.finish()
    var isDone = false
    let done = Task {
      await following.value
      isDone = true
    }
    await until {
      clock.advance(by: .seconds(1))
      return isDone
    }
    await done.value
  }

  @Test func theFirstRoomChangeReloadsAtOnce() async {
    let viewModel = await openDetails()
    viewModel.reloadClock = clock
    let following = Task { await viewModel.followChanges() }
    repository.roomChanges.continuation.yield(.info)
    #expect(await soon { repository.detailsCalls == 2 })
    await end(following)
  }

  @Test func laterReloadsKeepTheirSpacingAndTakeABurstAsOne() async {
    let viewModel = await openDetails()
    viewModel.reloadClock = clock
    let (gate, open) = AsyncStream<Void>.makeStream()
    repository.beforeDetails = { for await _ in gate {} }
    let following = Task { await viewModel.followChanges() }
    repository.roomChanges.continuation.yield(.info)
    #expect(await soon { repository.detailsCalls == 2 })
    for _ in 1...4 { repository.roomChanges.continuation.yield(.info) }
    #expect(await soon { repository.changeReads == 6 })
    open.finish()
    #expect(await soon { clock.sleeperCount == 1 })
    clock.advance(by: .milliseconds(299))
    #expect(clock.sleeperCount == 1)
    #expect(repository.detailsCalls == 2)
    clock.advance(by: .milliseconds(1))
    #expect(await soon { repository.detailsCalls == 3 })
    await end(following)
    #expect(repository.detailsCalls == 3)
  }

  @Test func aBurstOfMemberChangesReloadsOnceWithoutASync() async {
    let viewModel = await openDetails()
    repository.members = [alice, bob]
    await report(Array(repeating: .members, count: 10), to: viewModel)
    #expect(repository.membersCalls == 1)
    #expect(repository.membersNoSyncCalls == 1)
    #expect(viewModel.filteredMembers == [alice, bob])
  }

  @Test func aSlowFirstLoadDoesNotOverwriteANewerOne() async {
    let viewModel = await openDetails()
    let (gate, open) = AsyncStream<Void>.makeStream()
    repository.beforeMembers = { for await _ in gate {} }
    let slow = Task { await viewModel.load() }
    while repository.membersCalls < 2 { await Task.yield() }
    repository.members = [alice, bob]
    await report([.members], to: viewModel)
    open.finish()
    await slow.value
    #expect(viewModel.members == [alice, bob])
  }

  @Test func theSearchFollowsTheQueryAndTheMembers() async {
    let viewModel = await openDetails()
    viewModel.memberQuery = "bo"
    #expect(viewModel.filteredMembers.isEmpty)
    repository.members = [alice, bob]
    await report([.members], to: viewModel)
    #expect(viewModel.filteredMembers == [bob])
    viewModel.memberQuery = ""
    #expect(viewModel.filteredMembers == [alice, bob])
  }

  @Test func aSteadyStreamOfMemberChangesStillReloadsAfterTheLongestWait() async {
    let viewModel = await openDetails()
    viewModel.reloadClock = clock
    let following = Task { await viewModel.followChanges(settle: .milliseconds(300)) }
    for step in 1...15 {
      repository.roomChanges.continuation.yield(.members)
      await until { repository.changeReads > step && clock.sleeperCount == 2 }
      #expect(repository.membersNoSyncCalls == 0)
      clock.advance(by: .milliseconds(200))
    }
    await until { repository.membersNoSyncCalls == 1 }
    #expect(clock.sleeperCount == 0)
    repository.roomChanges.continuation.finish()
    await following.value
    #expect(repository.membersNoSyncCalls == 1)
  }

  @Test func afterAFailedFirstLoadAChangeLoadsAllTheMembers() async {
    repository.membersFail = true
    let viewModel = await openDetails()
    #expect(viewModel.members.isEmpty)
    repository.membersFail = false
    await report([.members], to: viewModel)
    #expect(repository.membersCalls == 2)
    #expect(repository.membersNoSyncCalls == 0)
    #expect(viewModel.members == [alice])
  }

  @Test func theSearchKeysAreBuiltOnlyWhenSomeoneSearches() async {
    let viewModel = await openDetails()
    var isBuilt = viewModel.directory != nil
    #expect(!isBuilt)
    viewModel.memberQuery = "al"
    isBuilt = viewModel.directory != nil
    #expect(isBuilt)
    #expect(viewModel.filteredMembers == [alice])
  }

  @Test func someoneWhoJoinsWhileTheComposerIsOpenIsOffered() async {
    repository.members = [alice]
    let viewModel = await openComposer(query: "@bo")
    #expect(viewModel.mentionSuggestions.isEmpty)
    let following = Task { await viewModel.followMemberChanges(settle: .zero) }
    await until { repository.changeReads == 1 }
    repository.members = [alice, bob]
    repository.roomChanges.continuation.yield(.members)
    await until { viewModel.mentionSuggestions == [bob] }
    repository.roomChanges.continuation.finish()
    await following.value
    #expect(repository.membersCalls == 1)
  }

  @Test func otherRoomChangesDoNotReloadTheMembersOfTheComposer() async {
    repository.members = [alice]
    let viewModel = await openComposer(query: "@al")
    let following = Task { await viewModel.followMemberChanges() }
    await until { repository.changeReads == 1 }
    for _ in 1...5 { repository.roomChanges.continuation.yield(.info) }
    await until { repository.changeReads == 6 }
    #expect(clock.sleeperCount == 0)
    repository.roomChanges.continuation.finish()
    await following.value
    #expect(repository.membersCalls == 1)
    #expect(repository.membersNoSyncCalls == 1)
  }

  @Test func afterAFailedFirstLoadTheComposerLoadsAllTheMembers() async {
    repository.members = [alice]
    repository.membersFail = true
    let viewModel = await openComposer(query: "@al")
    repository.membersFail = false
    let following = Task { await viewModel.followMemberChanges() }
    await until { viewModel.mentionSuggestions == [alice] }
    repository.roomChanges.continuation.finish()
    await following.value
    #expect(repository.membersCalls == 2)
    #expect(repository.membersNoSyncCalls == 0)
  }
}
