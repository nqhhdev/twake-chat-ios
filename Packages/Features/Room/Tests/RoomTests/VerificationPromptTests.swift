import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct VerificationPromptTests {
  private final class FakeVerification: PersonVerification {
    var state: DeviceVerificationState = .verified
    var personRequests: [PersonVerificationRequest] = []
    private(set) var verified: [String] = []
    func refreshState() async {}
    var reads: [PersonTrust] = []
    func trust(of userId: String) async -> PersonTrust {
      reads.isEmpty ? .unknown : reads.removeFirst()
    }
    func verify(userId: String) async { verified.append(userId) }
    func accept(_ request: PersonVerificationRequest) async {}
    func refuse(_ request: PersonVerificationRequest) async {}
    func ignore(_ request: PersonVerificationRequest) {}
  }

  private let bob = "@bob:example.org"

  private func viewModel(_ verification: FakeVerification) -> RoomViewModel {
    let viewModel = RoomViewModel(
      roomId: "!room:example.org", roomName: "Bob", repository: FakeTimelineRepository(),
      media: FakeMediaRepository())
    viewModel.personVerification = verification
    viewModel.members = [RoomMember(id: bob, displayName: "Bob", membership: .joined)]
    return viewModel
  }

  private func request(from userId: String) -> PersonVerificationRequest {
    PersonVerificationRequest(userId: userId, displayName: "Bob", flowId: "flow1")
  }

  @Test func onlyTheOtherPersonsRequestShowsAndOnlyInTheDirectChat() {
    let verification = FakeVerification()
    let viewModel = viewModel(verification)
    verification.personRequests = [request(from: "@eve:example.org")]
    viewModel.isDirect = true
    #expect(viewModel.verificationPrompt == nil)
    verification.personRequests = [request(from: bob)]
    #expect(viewModel.verificationPrompt == request(from: bob))
    viewModel.isDirect = false
    #expect(viewModel.verificationPrompt == nil)
  }

  @Test func theIdentityBannerVerifiesOnlyFromAVerifiedSession() async {
    let verification = FakeVerification()
    let viewModel = viewModel(verification)
    let warning = IdentityWarning(userId: bob, name: "Bob", kind: .verifiedChanged)
    viewModel.verifyAction(for: warning)?()
    await waitUntil { verification.verified == [bob] }
    verification.state = .unverified
    #expect(viewModel.verifyAction(for: warning) == nil)
  }

  @Test func aFailedIdentityReadStopsAndCanBeRetried() async {
    let verification = FakeVerification()
    verification.reads = [.unknown, .notVerified, .unknown]
    let model = PersonTrustModel()
    #expect(await model.read(bob, from: verification) == false)
    #expect(model.trust == .unknown)
    model.retry()
    #expect(model.trust == nil)
    #expect(await model.read(bob, from: verification))
    #expect(await model.read(bob, from: verification))
    #expect(model.trust == .notVerified)
  }
}
