import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct MemberReloadTests {
  private let repository = FakeRoomDetailsRepository()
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

  private func report(
    _ changes: [RoomChange], to viewModel: RoomDetailsViewModel,
    settle: Duration = .milliseconds(20)
  ) async {
    let following = Task { await viewModel.followChanges(settle: settle) }
    for change in changes { repository.roomChanges.continuation.yield(change) }
    repository.roomChanges.continuation.finish()
    await following.value
  }

  @Test func otherRoomChangesDoNotReloadTheMembers() async {
    let viewModel = await openDetails()
    await report(Array(repeating: .info, count: 50), to: viewModel)
    #expect(repository.membersCalls == 1)
    #expect(repository.membersNoSyncCalls == 0)
    #expect(repository.detailsCalls > 1)
  }

  @Test func aBurstOfMemberChangesReloadsOnceWithoutASync() async {
    let viewModel = await openDetails()
    repository.members = [alice, bob]
    await report(
      Array(repeating: .members, count: 10), to: viewModel, settle: .seconds(1))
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

  @Test func someoneWhoJoinsWhileTheComposerIsOpenIsOffered() async {
    repository.members = [alice]
    let viewModel = RoomViewModel(
      roomId: "!r:example.org", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository(), details: repository)
    viewModel.draft = "@bo"
    await viewModel.loadMembersIfNeeded()
    #expect(viewModel.mentionSuggestions.isEmpty)
    let following = Task { await viewModel.followMemberChanges(settle: .zero) }
    while repository.membersNoSyncCalls < 1 { await Task.yield() }
    repository.members = [alice, bob]
    repository.roomChanges.continuation.yield(.members)
    repository.roomChanges.continuation.finish()
    await following.value
    #expect(viewModel.mentionSuggestions == [bob])
    #expect(repository.membersCalls == 1)
  }
}
