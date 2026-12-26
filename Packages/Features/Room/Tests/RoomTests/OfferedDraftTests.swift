import Domain
import DomainTestSupport
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct OfferedDraftTests {
  private func room(_ repository: FakeTimelineRepository) -> RoomViewModel {
    RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
  }

  @Test func anEmptyComposerTakesTheTextWithoutSendingIt() async {
    let repository = FakeTimelineRepository()
    let viewModel = room(repository)

    await viewModel.offerDraft("See you at 5")

    #expect(viewModel.draft == "See you at 5")
    #expect(viewModel.offeredDraft == nil)
    #expect(!repository.calls.contains(.send("See you at 5")))
  }

  @Test func aSavedDraftIsReplacedOnlyWhenTheUserSaysSo() async {
    let repository = FakeTimelineRepository()
    repository.draft = "half written"
    let viewModel = room(repository)

    await viewModel.offerDraft("See you at 5")
    #expect(viewModel.draft == "half written")
    #expect(viewModel.offeredDraft == "See you at 5")

    viewModel.discardOfferedDraft()
    #expect(viewModel.draft == "half written")

    await viewModel.offerDraft("See you at 5")
    viewModel.replaceDraft(with: "See you at 5")
    #expect(viewModel.draft == "See you at 5")
    #expect(viewModel.offeredDraft == nil)
  }
}
