import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct SendFailureTests {
  private let repository = FakeTimelineRepository()

  private func viewModel() -> RoomViewModel {
    RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository())
  }

  private func message(
    _ failure: SendFailure?, sendState: TimelineMessage.SendState = .failed(isRecoverable: false),
    eventId: String? = nil, transactionId: String = "txn1"
  ) -> TimelineMessage {
    TimelineMessage(
      eventId: eventId, senderId: "@me:x", senderName: "Me", isOwn: true,
      date: Date(timeIntervalSince1970: 0), body: .text("Hi"), sendState: sendState,
      transactionId: eventId == nil ? transactionId : nil, sendFailure: failure)
  }

  private func publish(_ message: TimelineMessage, to viewModel: RoomViewModel) async {
    let item = TimelineItem(id: "1", kind: .message(message))
    repository.publish([item])
    await waitUntil { viewModel.state == .loaded([item]) }
  }

  private func started(_ failed: TimelineMessage) async -> (RoomViewModel, Task<Void, Never>) {
    let viewModel = viewModel()
    let task = Task { await viewModel.start() }
    await waitUntil { repository.calls.contains(.open) }
    await publish(failed, to: viewModel)
    return (viewModel, task)
  }

  private var resolutions: [FakeTimelineRepository.Call] {
    repository.calls.filter {
      switch $0 {
      case .resolve, .retry, .discard: true
      default: false
      }
    }
  }

  private func stop(_ task: Task<Void, Never>) async {
    repository.finish()
    await task.value
  }

  @Test(arguments: [
    (
      SendFailure.identityChanged(["@bob:x"]),
      SendResolution.withdrawVerification(userIds: ["@bob:x"])
    ),
    (.insecureDevices(["@bob:x": ["D1"]]), .trustDevices(["@bob:x": ["D1"]])),
  ])
  func aConfirmedResolutionNamesOnlyTheMessagesPeopleAndTheRowUpdates(
    failure: SendFailure, resolution: SendResolution
  ) async {
    let failed = message(failure)
    let (viewModel, task) = await started(failed)
    viewModel.showSendFailure(failed)
    #expect(viewModel.isShowingSendFailure(of: failed))
    #expect(RoomViewModel.resolution(for: failure) == resolution)
    await viewModel.resolveSendFailure(resolution, of: failed)
    #expect(resolutions == [.resolve("txn1", resolution)])
    #expect(!viewModel.isShowingSendFailure(of: failed))
    let sent = message(nil, sendState: .sent, eventId: "$1")
    await publish(sent, to: viewModel)
    #expect(sent.explainedFailure == nil)
    #expect(!viewModel.isShowingSendFailure(of: sent))
    await stop(task)
  }

  @Test func aResolutionForPeopleTheMessageNoLongerNamesDoesNothing() async {
    let failed = message(.identityChanged(["@bob:x"]))
    let (viewModel, task) = await started(failed)
    viewModel.showSendFailure(failed)
    await publish(message(.identityChanged(["@bob:x", "@eve:x"])), to: viewModel)
    await viewModel.resolveSendFailure(.withdrawVerification(userIds: ["@bob:x"]), of: failed)
    #expect(resolutions.isEmpty)
    #expect(viewModel.sendFailureError != nil)
    await stop(task)
  }

  @Test func aFailedResolutionKeepsTheSheetAndSaysSo() async {
    let failed = message(.identityChanged(["@bob:x"]))
    let (viewModel, task) = await started(failed)
    repository.actionResult = .failure(.requestFailed)
    viewModel.showSendFailure(failed)
    await viewModel.resolveSendFailure(.withdrawVerification(userIds: ["@bob:x"]), of: failed)
    #expect(viewModel.isShowingSendFailure(of: failed))
    #expect(viewModel.sendFailureError != nil)
    await stop(task)
  }

  @Test func aSlowResolutionLeavesAnotherMessagesSheetOpen() async {
    let first = message(.identityChanged(["@bob:x"]))
    let (viewModel, task) = await started(first)
    viewModel.showSendFailure(first)
    let other = message(.identityChanged(["@bob:x"]), transactionId: "txn2")
    repository.onResolve = { await viewModel.showSendFailure(other) }
    await viewModel.resolveSendFailure(.withdrawVerification(userIds: ["@bob:x"]), of: first)
    #expect(viewModel.isShowingSendFailure(of: other))
    await stop(task)
  }

  @Test func showingTheReasonSendsNothing() async {
    let failed = message(.identityChanged(["@bob:x"]))
    let (viewModel, task) = await started(failed)
    viewModel.showSendFailure(failed)
    viewModel.closeSendFailure()
    #expect(resolutions.isEmpty)
    await stop(task)
  }

  @Test func sendAgainAsksTheRepositoryToRetry() async {
    let viewModel = viewModel()
    let failed = message(.sessionExpired, sendState: .failed(isRecoverable: true))
    viewModel.showSendFailure(failed)
    await viewModel.sendAgain(failed)
    #expect(repository.calls == [.retry("txn1")])
    #expect(!viewModel.isShowingSendFailure(of: failed))
  }

  @Test func deleteDiscardsTheLocalEcho() async {
    let viewModel = viewModel()
    let failed = message(.invalidMedia)
    viewModel.showSendFailure(failed)
    await viewModel.deleteUnsent(failed)
    #expect(repository.calls == [.discard("txn1")])
    #expect(!viewModel.isShowingSendFailure(of: failed))
  }

  @Test func verifyOpensTheSessionPageOnlyAfterTheSheetCloses() {
    let viewModel = viewModel()
    var opened = 0
    viewModel.onFixSession = { opened += 1 }
    let failed = message(.verifyThisDevice)
    viewModel.showSendFailure(failed)
    viewModel.verifyAfterSendFailure()
    #expect(opened == 0)
    #expect(!viewModel.isShowingSendFailure(of: failed))
    viewModel.sendFailureDismissed()
    viewModel.sendFailureDismissed()
    #expect(opened == 1)
    #expect(repository.calls.isEmpty)
  }

  @Test func theNetworkAndSentMessagesHaveNothingToExplain() {
    #expect(message(.network, sendState: .failed(isRecoverable: true)).explainedFailure == nil)
    #expect(message(nil, sendState: .sent, eventId: "$1").explainedFailure == nil)
    #expect(message(nil).explainedFailure == .server(""))
  }

  @Test func theReasonNamesThePeople() {
    let viewModel = viewModel()
    #expect(
      viewModel.sendFailureReason(.identityChanged(["@bob:x"]))
        == "Not sent: identity changed for @bob:x")
  }
}
