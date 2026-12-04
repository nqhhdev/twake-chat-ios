import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct JoinRequestsViewModelTests {
  private final class Knocks: KnockRequestsRepository, @unchecked Sendable {
    var canReviewResult = true
    private(set) var accepted: [String] = []
    private(set) var declined: [String] = []
    private(set) var banned: [String] = []
    private(set) var markedSeen = 0
    var acceptFails = false
    let updates = AsyncStream<[JoinRequest]>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func requests(roomId: String) async -> AsyncStream<[JoinRequest]> { updates.stream }
    func canReview(roomId: String) async -> Bool { canReviewResult }
    func accept(id: String, roomId: String) async throws(KnockRequestsError) {
      if acceptFails { throw .requestFailed }
      accepted.append(id)
    }
    func decline(id: String, roomId: String) async throws(KnockRequestsError) {
      declined.append(id)
    }
    func declineAndBan(id: String, roomId: String) async throws(KnockRequestsError) {
      banned.append(id)
    }
    func markSeen(roomId: String) async { markedSeen += 1 }
  }

  private let ada = JoinRequest(
    id: "$a", userId: "@ada:example.org", displayName: "Ada", avatar: nil, reason: "Please",
    timestamp: Date(timeIntervalSince1970: 1_700_000_000), isSeen: false)

  private func viewModel(_ knocks: Knocks, requests: [JoinRequest]) -> JoinRequestsViewModel {
    knocks.updates.continuation.yield(requests)
    let viewModel = JoinRequestsViewModel(
      roomId: "!r:example.org", repository: knocks, media: FakeMediaRepository())
    viewModel.start()
    return viewModel
  }

  @Test func aMemberBelowInvitePowerSeesNoBanner() async {
    let knocks = Knocks()
    knocks.canReviewResult = false
    let viewModel = viewModel(knocks, requests: [ada])
    while viewModel.requests.isEmpty { await Task.yield() }
    #expect(!viewModel.showsBanner)
  }

  @Test func acceptCallsTheRepositoryAndRemovesTheRow() async {
    let knocks = Knocks()
    let viewModel = viewModel(knocks, requests: [ada])
    while viewModel.requests.isEmpty { await Task.yield() }
    #expect(viewModel.showsBanner)
    await viewModel.accept(ada)
    #expect(knocks.accepted == ["$a"])
    #expect(viewModel.requests.isEmpty)
    #expect(!viewModel.showsBanner)
  }

  @Test func aFailedAnswerKeepsTheRowAndShowsAnError() async {
    let knocks = Knocks()
    knocks.acceptFails = true
    let viewModel = viewModel(knocks, requests: [ada])
    while viewModel.requests.isEmpty { await Task.yield() }
    await viewModel.accept(ada)
    #expect(viewModel.requests.map(\.id) == ["$a"])
    #expect(viewModel.errorMessage != nil)
  }

  @Test func declineAndBanWaitsForConfirmation() async {
    let knocks = Knocks()
    let viewModel = viewModel(knocks, requests: [ada])
    while viewModel.requests.isEmpty { await Task.yield() }
    viewModel.prepareDeclineAndBan(ada)
    #expect(viewModel.pendingBan?.id == "$a")
    #expect(knocks.banned.isEmpty)
    await viewModel.confirmDeclineAndBan()
    #expect(knocks.banned == ["$a"])
    #expect(viewModel.requests.isEmpty)
    #expect(viewModel.pendingBan == nil)
  }
}
