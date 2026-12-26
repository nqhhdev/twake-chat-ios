import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct ChannelSettingsViewModelTests {
  private func details(isDirect: Bool = false) -> RoomDetails {
    RoomDetails(
      id: "!r:example.org", name: "News", topic: nil, alias: "#news:example.org",
      isDirect: isDirect, isEncrypted: false, isPublic: true, joinedMemberCount: 3)
  }

  private func loaded(_ channel: ChannelSettings?, isDirect: Bool = false) async -> (
    RoomDetailsViewModel, FakeRoomDetailsRepository
  ) {
    let repository = FakeRoomDetailsRepository()
    repository.detailsResult = .success(details(isDirect: isDirect))
    repository.channel = channel
    let viewModel = RoomDetailsViewModel(
      roomId: "!r:example.org", repository: repository, onLeft: {})
    await viewModel.load()
    return (viewModel, repository)
  }

  @Test func theOwnerTurnsGifsOffAndBackOn() async {
    let (viewModel, repository) = await loaded(ChannelSettings(isOwner: true, gifsEnabled: true))
    await viewModel.setGifs(false)
    #expect(viewModel.channel?.gifsEnabled == false)
    await viewModel.setGifs(true)
    #expect(viewModel.channel?.gifsEnabled == true)
    #expect(repository.channelChanges == ["gifs false", "gifs true"])
    #expect(viewModel.errorMessage == nil)
  }

  @Test func aMemberWhoIsNotTheOwnerChangesNothing() async {
    let (viewModel, repository) = await loaded(ChannelSettings(isOwner: false, gifsEnabled: true))
    await viewModel.setGifs(false)
    #expect(repository.channelChanges.isEmpty)
    #expect(viewModel.channel?.gifsEnabled == true)
  }

  @Test func aRefusedChangeGoesBack() async {
    let (viewModel, repository) = await loaded(ChannelSettings(isOwner: true, gifsEnabled: true))
    repository.channelFails = true
    await viewModel.setGifs(false)
    #expect(viewModel.channel?.gifsEnabled == true)
    #expect(viewModel.errorMessage == "Could not change the GIFs of this chat. Please try again.")
  }

  @Test func aDirectChatHasNoChannelSettings() async {
    let (viewModel, _) = await loaded(
      ChannelSettings(isOwner: true, gifsEnabled: true), isDirect: true)
    #expect(viewModel.channel == nil)
  }

  private func channel(
    canChange: Bool = true, isEnabled: Bool? = false, qualifies: Bool = true
  ) -> ChannelSettings {
    ChannelSettings(
      isOwner: canChange, gifsEnabled: true,
      publicPage: PublicPage(
        isEnabled: isEnabled, canChange: canChange,
        link: qualifies ? URL(string: "https://pages.example.org/b/news") : nil,
        isKnownNotPublic: !qualifies))
  }

  @Test func thePublicPageTurnsOnAndOff() async {
    let (viewModel, repository) = await loaded(channel())
    await viewModel.setPublicPage(true)
    #expect(viewModel.channel?.publicPage?.isEnabled == true)
    await viewModel.setPublicPage(false)
    #expect(viewModel.channel?.publicPage?.isEnabled == false)
    #expect(repository.channelChanges == ["public page true", "public page false"])
    #expect(viewModel.errorMessage == nil)
  }

  @Test func aRefusedPublicPageChangeGoesBack() async {
    let (viewModel, repository) = await loaded(channel())
    repository.channelFails = true
    await viewModel.setPublicPage(true)
    #expect(viewModel.channel?.publicPage?.isEnabled == false)
    #expect(
      viewModel.errorMessage
        == "Could not change the public web page of this channel. Please try again.")
  }

  @Test func aMemberWithoutTheRightSeesTheLinkOnlyWhileThePageIsOn() async {
    let (viewModel, repository) = await loaded(channel(canChange: false))
    #expect(viewModel.channel?.publicPage?.isShown == false)
    await viewModel.setPublicPage(true)
    #expect(repository.channelChanges.isEmpty)
    repository.channel = channel(canChange: false, isEnabled: true)
    await viewModel.loadChannel()
    #expect(viewModel.channel?.publicPage?.isShown == true)
  }

  @Test func changingGifsKeepsThePublicPage() async {
    let (viewModel, _) = await loaded(channel(isEnabled: true))
    await viewModel.setGifs(false)
    #expect(viewModel.channel?.publicPage?.isEnabled == true)
  }

  @Test func aFailedReloadAfterAChangeKeepsTheNewValue() async {
    let (viewModel, repository) = await loaded(channel())
    repository.publicPageReadFails = true
    await viewModel.setPublicPage(true)
    #expect(viewModel.channel?.publicPage?.isEnabled == true)
    #expect(viewModel.channel?.publicPage?.sharedLink != nil)
    #expect(viewModel.errorMessage == nil)
  }

  @Test func anUnreadablePageWithNoKnownValueShowsNothing() async {
    let (viewModel, repository) = await loaded(channel(isEnabled: nil))
    #expect(viewModel.channel?.publicPage?.isShown == false)
    await viewModel.setPublicPage(true)
    #expect(repository.channelChanges.isEmpty)
  }

  @Test func aPageLeftOnInARoomNoLongerPublicCanOnlyBeTurnedOff() async {
    let (viewModel, repository) = await loaded(channel(isEnabled: true, qualifies: false))
    #expect(viewModel.channel?.publicPage?.showsSwitch == true)
    #expect(viewModel.channel?.publicPage?.sharedLink == nil)
    await viewModel.setPublicPage(false)
    #expect(viewModel.channel?.publicPage?.isShown == false)
    await viewModel.setPublicPage(true)
    #expect(repository.channelChanges == ["public page false"])
  }
}
