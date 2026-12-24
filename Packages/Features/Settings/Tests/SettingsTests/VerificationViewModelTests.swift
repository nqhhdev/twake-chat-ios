import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import Settings

/// Emoji verification: asking another device, a request from another device, comparing, and the devices list.
@MainActor
struct VerificationViewModelTests {
  private actor FakeVerification: VerificationRepository {
    private var continuation: AsyncStream<VerificationStep>.Continuation?
    private(set) var calls: [String] = []
    var current: DeviceVerificationState = .unverified
    var identities: [String: PersonTrust] = [:]
    var requestFails = false
    var holdsRequests = false
    var requestIsGone = false
    private var held: [CheckedContinuation<Bool, Never>] = []

    var heldCount: Int { held.count }
    func holdRequests() { holdsRequests = true }
    func loseRequests() { requestIsGone = true }
    func release(failing: Bool = false) {
      holdsRequests = false
      for continuation in held { continuation.resume(returning: failing) }
      held = []
    }

    func setTrust(_ trust: PersonTrust, of userId: String) { identities[userId] = trust }
    func failRequests() { requestFails = true }
    func trust(of userId: String) async -> PersonTrust { identities[userId] ?? .unknown }
    func requestVerification(of userId: String) async throws(VerificationError) {
      calls.append("request \(userId)")
      var fails = requestFails
      if holdsRequests { fails = await withCheckedContinuation { held.append($0) } }
      if fails { throw .requestFailed }
    }
    func acceptRequest(_ request: PersonVerificationRequest) async throws(VerificationError) {
      calls.append("accept \(request.flowId)")
      if requestIsGone { throw .requestGone }
    }
    func refuseRequest(_ request: PersonVerificationRequest) async throws(VerificationError) {
      calls.append("refuse \(request.flowId)")
    }

    func state() async -> DeviceVerificationState { current }
    func steps() async -> AsyncStream<VerificationStep> {
      let (stream, continuation) = AsyncStream<VerificationStep>.makeStream()
      self.continuation = continuation
      return stream
    }
    var isFollowed: Bool { continuation != nil }
    func send(_ step: VerificationStep) {
      if step == .verified { current = .verified }
      continuation?.yield(step)
    }
    func finish() { continuation?.finish() }
    func requestVerification() async throws(VerificationError) { calls.append("request") }
    func acceptRequest() async throws(VerificationError) { calls.append("accept") }
    func confirm() async throws(VerificationError) { calls.append("confirm") }
    func decline() async throws(VerificationError) { calls.append("decline") }
    func cancel() async { calls.append("cancel") }
  }

  @Test func startingWaitsForTheOtherDeviceThenComparesAndVerifies() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let following = Task { await viewModel.follow() }
    await waitUntil { await fake.isFollowed }
    await viewModel.start()
    #expect(viewModel.step == .waitingForOtherDevice)
    let emojis = [VerificationEmoji(symbol: "🐶", name: "Dog")]
    await fake.send(.emojis(emojis))
    await waitUntil { viewModel.step == .emojis(emojis) }
    await viewModel.confirm()
    await fake.send(.verified)
    await waitUntil { viewModel.state == .verified }
    #expect(await fake.calls == ["request", "confirm"])
    await fake.finish()
    await following.value
  }

  @Test func aRequestFromAnotherDeviceOpensTheSheetUntilDismissed() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let following = Task { await viewModel.follow() }
    await waitUntil { await fake.isFollowed }
    await fake.send(.incomingRequest(deviceName: "Web"))
    await waitUntil { viewModel.isPresentingRequest }
    await viewModel.accept()
    await fake.send(.starting)
    await waitUntil { viewModel.step == .starting }
    #expect(viewModel.isPresentingRequest)
    await viewModel.dismiss()
    #expect(!viewModel.isPresentingRequest)
    #expect(await fake.calls == ["accept", "cancel"])
    await fake.finish()
    await following.value
  }

  private let bob = "@bob:example.org"
  private let emojis = [VerificationEmoji(symbol: "🐶", name: "Dog")]

  private func request(_ flowId: String = "flow1") -> PersonVerificationRequest {
    PersonVerificationRequest(userId: bob, displayName: "Bob", flowId: flowId)
  }

  private var eve: PersonVerificationRequest {
    PersonVerificationRequest(userId: "@eve:example.org", displayName: "Eve", flowId: "flow9")
  }

  private func following(
    _ fake: FakeVerification, _ viewModel: VerificationViewModel
  ) async -> Task<Void, Never> {
    let task = Task { await viewModel.follow() }
    await waitUntil { await fake.isFollowed }
    return task
  }

  private func stop(_ task: Task<Void, Never>, _ fake: FakeVerification) async {
    await fake.finish()
    await task.value
  }

  @Test func aPersonIsVerifiedOnlyWhenTheIdentitySaysSo() async {
    let fake = FakeVerification()
    await fake.setTrust(.notVerified, of: bob)
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await viewModel.verify(userId: bob)
    #expect(viewModel.peer == bob)
    #expect(viewModel.isPresentingRequest)
    await fake.send(.emojis(emojis))
    await waitUntil { viewModel.step == .emojis(emojis) }
    await viewModel.confirm()
    await fake.send(.verified)
    await waitUntil { viewModel.peerTrust == .notVerified }
    #expect(viewModel.step == .verified)
    #expect(await viewModel.trust(of: bob) == .notVerified)
    await fake.setTrust(.verified, of: bob)
    await viewModel.refreshPeerTrust()
    #expect(viewModel.peerTrust == .verified)
    #expect(await viewModel.trust(of: bob) == .verified)
    #expect(await fake.calls == ["request \(bob)", "confirm"])
    await stop(task, fake)
  }

  @Test func aMismatchAndACancelFromTheOtherSideEndTheFlow() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await viewModel.verify(userId: bob)
    await fake.send(.emojis(emojis))
    await waitUntil { viewModel.step == .emojis(emojis) }
    await viewModel.decline()
    await fake.send(.cancelled)
    await waitUntil { viewModel.step == .cancelled }
    await fake.send(.verified)
    await viewModel.dismiss()
    #expect(viewModel.step == nil)
    #expect(await fake.calls == ["request \(bob)", "decline"])
    await stop(task, fake)
  }

  @Test func aRequestThatCannotStartShowsFailedAndFreesTheFlowWhenClosed() async {
    let fake = FakeVerification()
    await fake.failRequests()
    let viewModel = VerificationViewModel(repository: fake)
    await viewModel.verify(userId: bob)
    #expect(viewModel.step == .failed)
    await viewModel.dismiss()
    #expect(await fake.calls == ["request \(bob)", "cancel"])
  }

  @Test func aPersonsRequestOpensNothingUntilAccepted() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await waitUntil { viewModel.personRequests == [request()] }
    #expect(viewModel.step == nil)
    #expect(!viewModel.isPresentingRequest)
    #expect(await fake.calls.isEmpty)
    await viewModel.accept(request())
    #expect(viewModel.step == .starting)
    #expect(viewModel.peer == bob)
    #expect(viewModel.personRequests.isEmpty)
    #expect(await fake.calls == ["accept flow1"])
    await stop(task, fake)
  }

  @Test func refusingAnswersAndIgnoringSendsNothing() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await waitUntil { !viewModel.personRequests.isEmpty }
    viewModel.ignore(request())
    #expect(await fake.calls.isEmpty)
    await fake.send(.personRequest(request("flow2")))
    await waitUntil { !viewModel.personRequests.isEmpty }
    await viewModel.refuse(request("flow2"))
    #expect(viewModel.personRequests.isEmpty)
    #expect(viewModel.step == nil)
    #expect(await fake.calls == ["refuse flow2"])
    await stop(task, fake)
  }

  @Test func theLatestRequestOfOnePersonReplacesTheOther() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await fake.send(.personRequest(request("flow2")))
    await waitUntil { viewModel.personRequests == [request("flow2")] }
    await viewModel.accept(request())
    #expect(await fake.calls.isEmpty)
    await stop(task, fake)
  }

  @Test func aRequestDuringAnotherFlowNeverTakesItOver() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await viewModel.verify(userId: bob)
    await fake.send(.personRequest(eve))
    await fake.send(.incomingRequest(deviceName: "Web"))
    await fake.send(.emojis(emojis))
    await waitUntil { viewModel.step == .emojis(emojis) }
    #expect(viewModel.peer == bob)
    await viewModel.accept(eve)
    await viewModel.refuse(eve)
    #expect(await fake.calls == ["request \(bob)"])
    await stop(task, fake)
  }

  @Test func anOwnDeviceRequestIsNotMixedWithAPendingPerson() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await fake.send(.incomingRequest(deviceName: "Web"))
    await waitUntil { viewModel.step == .incomingRequest(deviceName: "Web") }
    #expect(viewModel.peer == nil)
    await viewModel.accept()
    #expect(viewModel.personRequests == [request()])
    #expect(await fake.calls == ["accept"])
    await stop(task, fake)
  }

  private actor Timer {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var count: Int { waiting.count }
    func wait() async { await withCheckedContinuation { waiting.append($0) } }
    func fire() {
      for continuation in waiting { continuation.resume() }
      waiting = []
    }
  }

  @Test func anUnansweredRequestAndAStuckFlowExpire() async {
    let fake = FakeVerification()
    let timer = Timer()
    let viewModel = VerificationViewModel(repository: fake)
    viewModel.pause = { _ in await timer.wait() }
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await waitUntil { await timer.count == 1 }
    #expect(viewModel.personRequests == [request()])
    await timer.fire()
    await waitUntil { viewModel.personRequests.isEmpty }
    await viewModel.verify(userId: bob)
    await waitUntil { await timer.count == 1 }
    await timer.fire()
    await waitUntil { viewModel.step == .failed }
    await waitUntil { await fake.calls == ["request \(bob)", "cancel"] }
    await stop(task, fake)
  }

  @Test func cancellingWhileTheRequestIsSentCancelsItOnceSent() async {
    let fake = FakeVerification()
    await fake.holdRequests()
    let viewModel = VerificationViewModel(repository: fake)
    let sending = Task { await viewModel.verify(userId: bob) }
    await waitUntil { await fake.heldCount == 1 }
    await viewModel.dismiss()
    await fake.release()
    await sending.value
    #expect(viewModel.step == nil)
    #expect(await fake.calls == ["request \(bob)", "cancel", "cancel"])
  }

  @Test func aLateErrorAndItsStepsLeaveTheNewerFlowAlone() async {
    let fake = FakeVerification()
    await fake.holdRequests()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    let first = Task { await viewModel.verify(userId: bob) }
    await waitUntil { await fake.heldCount == 1 }
    await viewModel.dismiss()
    let second = Task { await viewModel.verify(userId: eve.userId) }
    await waitUntil { viewModel.peer == eve.userId }
    await fake.send(.emojis(emojis))
    await fake.send(.personRequest(request()))
    await waitUntil { !viewModel.personRequests.isEmpty }
    #expect(viewModel.step == .waitingForOtherDevice)
    #expect(await fake.calls == ["request \(bob)", "cancel"])
    await fake.release(failing: true)
    await first.value
    await second.value
    #expect(viewModel.step == .waitingForOtherDevice)
    #expect(viewModel.peer == eve.userId)
    #expect(await fake.calls == ["request \(bob)", "cancel", "request \(eve.userId)"])
    await stop(task, fake)
  }

  @Test func verifyingAPersonWhoAlreadyAskedAcceptsTheirRequest() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await waitUntil { !viewModel.personRequests.isEmpty }
    await viewModel.verify(userId: bob)
    #expect(viewModel.step == .starting)
    #expect(await fake.calls == ["accept flow1"])
    await stop(task, fake)
  }

  @Test func crossedRequestsStopBothAndOfferToTryAgain() async {
    let fake = FakeVerification()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await viewModel.verify(userId: bob)
    await fake.send(.personRequest(request()))
    await waitUntil { viewModel.step == .cancelled }
    #expect(viewModel.notice != nil)
    #expect(viewModel.offersRetry)
    #expect(viewModel.personRequests.isEmpty)
    await waitUntil { await fake.calls == ["request \(bob)", "cancel"] }
    await viewModel.verify(userId: bob)
    #expect(viewModel.step == .waitingForOtherDevice)
    #expect(viewModel.notice == nil)
    #expect(!viewModel.offersRetry)
    #expect(await fake.calls == ["request \(bob)", "cancel", "request \(bob)"])
    await stop(task, fake)
  }

  @Test func answeringACancelledRequestSaysSoAndFreesTheFlow() async {
    let fake = FakeVerification()
    await fake.loseRequests()
    let viewModel = VerificationViewModel(repository: fake)
    let task = await following(fake, viewModel)
    await fake.send(.personRequest(request()))
    await waitUntil { !viewModel.personRequests.isEmpty }
    await viewModel.accept(request())
    #expect(viewModel.step == .cancelled)
    #expect(viewModel.notice != nil)
    await viewModel.verify(userId: eve.userId)
    #expect(viewModel.step == .waitingForOtherDevice)
    await stop(task, fake)
  }

  private struct FakeDevices: DevicesRepository {
    let renamed: @Sendable (String, String) -> Void
    func devices() async throws(DevicesError) -> [DeviceSession] {
      [DeviceSession(id: "ME", displayName: "iPhone", lastSeen: nil, isCurrent: true)]
    }
    func rename(deviceId: String, to name: String) async throws(DevicesError) {
      renamed(deviceId, name)
    }
  }

  @Test func devicesLoadAndRenameTrimsTheName() async {
    let renamed = Renamed()
    let viewModel = DevicesViewModel(repository: FakeDevices { renamed.set($0, $1) })
    await viewModel.load()
    guard case .loaded(let devices) = viewModel.state else {
      Issue.record("devices did not load")
      return
    }
    await viewModel.rename(devices[0], to: "  Work phone ")
    #expect(renamed.value == "ME Work phone")
  }

  private final class Renamed: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = ""
    var value: String { lock.withLock { stored } }
    func set(_ id: String, _ name: String) { lock.withLock { stored = "\(id) \(name)" } }
  }

  private actor SigningOut: DevicesRepository {
    private(set) var calls: [[String]] = []
    private(set) var auths: [DeviceAuth?] = []
    func devices() async throws(DevicesError) -> [DeviceSession] {
      [
        DeviceSession(id: "ME", displayName: "iPhone", lastSeen: nil, isCurrent: true),
        DeviceSession(id: "WEB", displayName: "Web", lastSeen: nil, isCurrent: false),
      ]
    }
    func rename(deviceId: String, to name: String) async throws(DevicesError) {}
    func signOut(deviceIds: [String], auth: DeviceAuth?) async throws(DevicesError)
      -> DeviceSignOut
    {
      calls.append(deviceIds)
      auths.append(auth)
      return auth == nil
        ? .needsConfirmation(.init(session: "S1", webURL: nil, acceptsPassword: true)) : .done
    }
  }

  @Test func signingOutOthersAsksForThePasswordThenRetries() async {
    let fake = SigningOut()
    let viewModel = DevicesViewModel(repository: fake)
    await viewModel.load()
    await viewModel.signOut(viewModel.otherDevices)
    #expect(viewModel.pendingSignOut?.challenge.session == "S1")
    await viewModel.confirmSignOut(password: "secret")
    #expect(viewModel.pendingSignOut == nil)
    #expect(await fake.calls == [["WEB"], ["WEB"]])
    #expect(await fake.auths == [nil, .password("secret", session: "S1")])
    #expect(viewModel.errorMessage == nil)
  }
}
