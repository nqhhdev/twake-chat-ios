import Domain
import Foundation
import MatrixRustSDK

/// `VerificationRepository` on the SDK's session verification controller (ADR 0006): its delegate's callbacks become
/// `VerificationStep`s. The controller is made once per signed-in client and kept, so a request from another device
/// reaches the app while it runs. Nothing here logs.
public actor VerificationProxy: VerificationRepository {
  private let clientProxy: @Sendable () async -> ClientProxy?
  private var controller: SessionVerificationController?
  private var owner: ObjectIdentifier?
  private var startsSas = false
  private var delegate: Delegate?
  private var continuation: AsyncStream<VerificationStep>.Continuation?

  public init(authentication: MatrixAuthenticationRepository) {
    clientProxy = { await authentication.clientProxy }
  }

  public func state() async -> DeviceVerificationState {
    guard let client = await clientProxy() else { return .unknown }
    switch client.client.encryption().verificationState() {
    case .verified: return .verified
    case .unverified: return .unverified
    case .unknown: return .unknown
    }
  }

  public func steps() async -> AsyncStream<VerificationStep> {
    let (stream, continuation) = AsyncStream<VerificationStep>.makeStream(
      bufferingPolicy: .bufferingNewest(16))
    self.continuation?.finish()
    self.continuation = continuation
    _ = try? await activeController()
    return stream
  }

  public func trust(of userId: String) async -> PersonTrust {
    guard let client = await clientProxy() else { return .unknown }
    do {
      guard
        let identity = try await client.client.encryption().userIdentity(
          userId: userId, fallbackToServer: true)
      else { return .noKeys }
      return identity.isVerified() && !identity.hasVerificationViolation()
        ? .verified : .notVerified
    } catch {
      return .unknown
    }
  }

  public func requestVerification(of userId: String) async throws(VerificationError) {
    let controller = try await activeController()
    startsSas = true
    do {
      try await controller.requestUserVerification(userId: userId)
      continuation?.yield(.waitingForOtherDevice)
    } catch {
      throw .requestFailed
    }
  }

  public func acceptRequest(_ request: PersonVerificationRequest) async throws(VerificationError) {
    let controller = try await activeController()
    startsSas = false
    do {
      try await controller.acknowledgeVerificationRequest(
        senderId: request.userId, flowId: request.flowId)
    } catch {
      throw Self.acknowledgeFailure(error)
    }
    if (try? await controller.acknowledgeVerificationRequest(
      senderId: request.userId, flowId: request.flowId)) != nil
    {
      throw .requestGone
    }
    do {
      try await controller.acceptVerificationRequest()
      continuation?.yield(.starting)
    } catch {
      throw .requestFailed
    }
  }

  private static func acknowledgeFailure(_ error: any Error) -> VerificationError {
    guard case ClientError.Generic(let message, _) = error,
      message.contains("Unknown session verification request")
    else { return .requestFailed }
    return .requestGone
  }

  public func refuseRequest(_ request: PersonVerificationRequest) async throws(VerificationError) {
    let controller = try await activeController()
    do {
      try await controller.acknowledgeVerificationRequest(
        senderId: request.userId, flowId: request.flowId)
      try await controller.cancelVerification()
    } catch {
      throw .requestFailed
    }
  }

  public func requestVerification() async throws(VerificationError) {
    let controller = try await activeController()
    startsSas = true
    do {
      try await controller.requestDeviceVerification()
      continuation?.yield(.waitingForOtherDevice)
    } catch {
      throw .requestFailed
    }
  }

  public func acceptRequest() async throws(VerificationError) {
    let controller = try await activeController()
    startsSas = false
    do {
      try await controller.acceptVerificationRequest()
      continuation?.yield(.starting)
    } catch {
      throw .requestFailed
    }
  }

  public func confirm() async throws(VerificationError) {
    let controller = try await activeController()
    do { try await controller.approveVerification() } catch { throw .requestFailed }
  }

  public func decline() async throws(VerificationError) {
    let controller = try await activeController()
    do { try await controller.declineVerification() } catch { throw .requestFailed }
  }

  public func cancel() async {
    try? await controller?.cancelVerification()
  }

  /// The controller, made once with its delegate.
  private func activeController() async throws(VerificationError) -> SessionVerificationController {
    guard let client = await clientProxy() else { throw .notSignedIn }
    let current = ObjectIdentifier(client.client)
    if let controller, owner == current { return controller }
    guard let ownId = try? client.client.userId(),
      let made = try? await client.client.getSessionVerificationController()
    else { throw .requestFailed }
    let delegate = Delegate { [weak self] step in
      Task { await self?.publish(step) }
    } received: { [weak self] details in
      Task { await self?.receive(details, ownId: ownId) }
    } accepted: { [weak self] in
      Task { await self?.otherSideAccepted() }
    }
    made.setDelegate(delegate: delegate)
    controller = made
    owner = current
    self.delegate = delegate
    return made
  }

  private func receive(_ details: SessionVerificationRequestDetails, ownId: String) async {
    let sender = details.senderProfile.userId
    guard sender == ownId else {
      publish(
        .personRequest(
          PersonVerificationRequest(
            userId: sender, displayName: details.senderProfile.displayName, flowId: details.flowId))
      )
      return
    }
    do {
      try await controller?.acknowledgeVerificationRequest(senderId: sender, flowId: details.flowId)
    } catch {
      return
    }
    startsSas = false
    publish(.incomingRequest(deviceName: details.deviceDisplayName ?? details.deviceId))
  }

  private func otherSideAccepted() async {
    publish(.starting)
    if startsSas {
      startsSas = false
      try? await controller?.startSasVerification()
    }
  }

  private func publish(_ step: VerificationStep) {
    continuation?.yield(step)
  }

  /// The SDK's callbacks, on its own threads.
  private final class Delegate: SessionVerificationControllerDelegate, @unchecked Sendable {
    private let send: @Sendable (VerificationStep) -> Void
    private let received: @Sendable (SessionVerificationRequestDetails) -> Void
    private let accepted: @Sendable () -> Void

    init(
      _ send: @escaping @Sendable (VerificationStep) -> Void,
      received: @escaping @Sendable (SessionVerificationRequestDetails) -> Void,
      accepted: @escaping @Sendable () -> Void
    ) {
      self.send = send
      self.received = received
      self.accepted = accepted
    }

    func didReceiveVerificationRequest(details: SessionVerificationRequestDetails) {
      received(details)
    }

    func didAcceptVerificationRequest() { accepted() }
    func didStartSasVerification() { send(.starting) }

    func didReceiveVerificationData(data: SessionVerificationData) {
      switch data {
      case .emojis(let emojis, _):
        send(.emojis(emojis.map { VerificationEmoji(symbol: $0.symbol(), name: $0.description()) }))
      case .decimals(let values):
        send(.numbers(values.map(Int.init)))
      }
    }

    func didFail() { send(.failed) }
    func didCancel() { send(.cancelled) }
    func didFinish() { send(.verified) }
  }
}
