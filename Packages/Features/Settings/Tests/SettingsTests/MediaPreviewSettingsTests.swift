import Domain
import DomainFakes
import DomainTestSupport
import SettingsTestSupport
import Testing

@testable import Settings

@MainActor
struct MediaPreviewSettingsTests {
  private let previews = FakeMediaPreviewRepository()

  private func viewModel() -> SettingsViewModel {
    let viewModel = SettingsViewModel(
      userId: "@alice:example.org", repository: FakeAccountSettingsRepository()
    ) { true }
    viewModel.mediaPreviews = previews
    return viewModel
  }

  @Test func bothChoicesAreSaved() async {
    let viewModel = viewModel()

    await viewModel.setMediaPreviews(.privateChats)
    await viewModel.setShowsInviteAvatars(false)

    let expected = MediaPreviewConfig(previews: .privateChats, showsInviteAvatars: false)
    #expect(previews.lastKnown() == expected)
    #expect(viewModel.mediaPreviewConfig == expected)
    #expect(viewModel.mediaPreviewError == nil)
  }

  @Test func aRefusedChangeGoesBackAndSaysSo() async {
    let viewModel = viewModel()
    previews.refuse()

    await viewModel.setMediaPreviews(.never)
    #expect(viewModel.mediaPreviewConfig == .standard)
    #expect(viewModel.mediaPreviewError != nil)

    await viewModel.setShowsInviteAvatars(false)
    #expect(viewModel.mediaPreviewConfig == .standard)
  }

  @Test func aChangeFromAnotherClientShows() async {
    let viewModel = viewModel()
    let following = Task { await viewModel.followMediaPreviews() }
    defer { following.cancel() }
    await waitUntil { previews.followerCount == 1 }

    previews.change(to: MediaPreviewConfig(previews: .never))

    await waitUntil { viewModel.mediaPreviewConfig?.previews == .never }
  }
}
