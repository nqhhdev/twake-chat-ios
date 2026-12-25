import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct HistoryVisibilityViewModelTests {
  private func details(
    _ visibility: RoomDetails.HistoryVisibility, canChange: Bool = true, isEncrypted: Bool = true,
    isDirect: Bool = false
  ) -> RoomDetails {
    RoomDetails(
      id: "!r:example.org", name: "Team", topic: nil, alias: nil, isDirect: isDirect,
      isEncrypted: isEncrypted, isPublic: false, joinedMemberCount: 2,
      historyVisibility: visibility, canChangeHistoryVisibility: canChange)
  }

  private func loaded(_ details: RoomDetails) async -> (
    RoomDetailsViewModel, FakeRoomDetailsRepository
  ) {
    let repository = FakeRoomDetailsRepository()
    repository.detailsResult = .success(details)
    let viewModel = RoomDetailsViewModel(
      roomId: "!r:example.org", repository: repository, onLeft: {})
    await viewModel.load()
    return (viewModel, repository)
  }

  @Test func aNarrowerChoiceIsSentAtOnceAndKeptUntilTheSyncReportsIt() async {
    let (viewModel, repository) = await loaded(details(.shared))
    await viewModel.chooseHistory(.joined)
    #expect(repository.changes == ["history joined"])
    #expect(viewModel.historyToConfirm == nil)
    #expect(viewModel.shownHistory == .joined)
    repository.detailsResult = .success(details(.joined))
    await viewModel.load()
    #expect(viewModel.shownHistory == .joined)
    repository.detailsResult = .success(details(.invited))
    await viewModel.load()
    #expect(viewModel.shownHistory == .invited)
  }

  @Test func aWiderChoiceAsksFirst() async {
    let (viewModel, repository) = await loaded(details(.joined))
    await viewModel.chooseHistory(.shared)
    #expect(repository.changes.isEmpty)
    #expect(viewModel.historyToConfirm == .shared)
    #expect(viewModel.shownHistory == .joined)
    await viewModel.confirmHistory(.shared)
    #expect(repository.changes == ["history shared"])
    #expect(viewModel.shownHistory == .shared)
    #expect(viewModel.historyToConfirm == nil)
  }

  @Test func aFailureRestoresTheValueWithAnError() async {
    let (viewModel, repository) = await loaded(details(.shared))
    repository.changeResult = .failure(.requestFailed)
    await viewModel.chooseHistory(.joined)
    #expect(viewModel.shownHistory == .shared)
    #expect(
      viewModel.historyError == "Could not change who can read the history. Please try again.")
    #expect(!viewModel.isChangingHistory)
    repository.changeResult = .success(())
    await viewModel.chooseHistory(.joined)
    #expect(viewModel.historyError == nil)
    #expect(viewModel.shownHistory == .joined)
  }

  @Test func aSecondChoiceWaitsForTheFirstAndAClosedScreenDoesNotStopIt() async {
    let (viewModel, repository) = await loaded(details(.shared))
    let started = AsyncStream<Void>.makeStream()
    let answer = AsyncStream<Void>.makeStream()
    repository.beforeHistoryChange = {
      started.continuation.yield()
      for await _ in answer.stream { break }
    }
    let first = Task { await viewModel.chooseHistory(.joined) }
    for await _ in started.stream { break }
    #expect(viewModel.isChangingHistory)
    await viewModel.chooseHistory(.invited)
    viewModel.cancelLeaveCheck()
    answer.continuation.yield()
    await first.value
    #expect(repository.changes == ["history joined"])
    #expect(viewModel.shownHistory == .joined)
    #expect(!viewModel.isChangingHistory)
  }

  @Test func withoutThePowerLevelNothingIsSent() async {
    let (viewModel, repository) = await loaded(details(.shared, canChange: false))
    await viewModel.chooseHistory(.joined)
    await viewModel.confirmHistory(.worldReadable)
    #expect(repository.changes.isEmpty)
  }

  @Test func aLevelRemovedWhileTheQuestionIsOpenStopsTheChange() async {
    let (viewModel, repository) = await loaded(details(.joined))
    await viewModel.chooseHistory(.shared)
    repository.detailsResult = .success(details(.joined, canChange: false))
    await viewModel.load()
    await viewModel.confirmHistory(.shared)
    #expect(repository.changes.isEmpty)
    #expect(viewModel.shownHistory == .joined)
  }

  @Test func anUnknownValueIsShownAndNeverOverwritten() async {
    let (viewModel, repository) = await loaded(details(.unknown("org.example.later")))
    await viewModel.chooseHistory(.joined)
    await viewModel.confirmHistory(.shared)
    #expect(viewModel.shownHistory == .unknown("org.example.later"))
    #expect(repository.changes.isEmpty)
  }

  @Test func aDirectChatIsNotChanged() async {
    let (viewModel, repository) = await loaded(details(.shared, isDirect: true))
    await viewModel.chooseHistory(.joined)
    #expect(repository.changes.isEmpty)
  }

  @Test func anEncryptedChatDoesNotOfferEveryoneUnlessItIsSetAlready() async {
    #expect(
      HistoryVisibilitySection.choices(isEncrypted: true, current: .shared)
        == [.joined, .invited, .shared])
    #expect(
      HistoryVisibilitySection.choices(isEncrypted: true, current: .worldReadable)
        == [.joined, .invited, .shared, .worldReadable])
    let (viewModel, repository) = await loaded(details(.shared))
    await viewModel.chooseHistory(.worldReadable)
    #expect(viewModel.historyToConfirm == nil)
    #expect(repository.changes.isEmpty)
  }

  @Test func anUnencryptedChatOffersEveryoneAfterAsking() async {
    let (viewModel, repository) = await loaded(details(.shared, isEncrypted: false))
    #expect(
      HistoryVisibilitySection.choices(isEncrypted: false, current: .shared)
        == [.joined, .invited, .shared, .worldReadable])
    await viewModel.chooseHistory(.worldReadable)
    #expect(viewModel.historyToConfirm == .worldReadable)
    await viewModel.confirmHistory(.worldReadable)
    #expect(repository.changes == ["history worldReadable"])
  }
}
