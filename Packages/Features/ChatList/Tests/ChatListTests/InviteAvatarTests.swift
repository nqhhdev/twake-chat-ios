import ChatListTestSupport
import Domain
import DomainFakes
import DomainTestSupport
import Testing

@testable import ChatList

@MainActor
struct InviteAvatarTests {
  private let previews = FakeMediaPreviewRepository(
    MediaPreviewConfig(showsInviteAvatars: false))

  private func room(isInvite: Bool) -> RoomSummary {
    RoomSummary(
      id: "!r:example.org", name: "Team", lastMessageText: nil, lastMessageSender: nil,
      lastActivity: nil, avatar: MediaReference(source: "mxc://example.org/a"),
      isInvite: isInvite)
  }

  @Test func theAvatarOfAnInvitationIsNotAskedForWhenTurnedOff() {
    let viewModel = ChatListViewModel(repository: FakeRoomListRepository(), logOut: { true })
    viewModel.mediaPreviews = previews

    #expect(viewModel.avatar(of: room(isInvite: true)) == nil)
    #expect(viewModel.avatar(of: room(isInvite: false)) != nil)
  }

  @Test func theAvatarWaitsWhileThePolicyIsUnknown() {
    let viewModel = ChatListViewModel(repository: FakeRoomListRepository(), logOut: { true })
    viewModel.mediaPreviews = FakeMediaPreviewRepository(nil)

    #expect(viewModel.avatar(of: room(isInvite: true)) == nil)
    #expect(viewModel.avatar(of: room(isInvite: false)) != nil)
  }

  @Test func aChangeFromAnotherClientShowsTheAvatarAtOnce() async {
    let viewModel = ChatListViewModel(repository: FakeRoomListRepository(), logOut: { true })
    viewModel.mediaPreviews = previews
    let started = Task { await viewModel.start() }
    defer { started.cancel() }
    await waitUntil { previews.followerCount == 1 }

    previews.change(to: .standard)

    await waitUntil { viewModel.avatar(of: room(isInvite: true)) != nil }
  }
}
