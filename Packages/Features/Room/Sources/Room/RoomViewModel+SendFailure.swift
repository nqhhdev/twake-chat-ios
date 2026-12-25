import Domain
import Foundation

extension TimelineMessage {
  var explainedFailure: SendFailure? {
    guard isOwn, case .failed(let isRecoverable) = sendState else { return nil }
    if let sendFailure { return sendFailure == .network ? nil : sendFailure }
    return isRecoverable ? nil : .server("")
  }
}

extension TimelineMessage {
  var isText: Bool {
    switch body {
    case .text, .emote, .notice: true
    default: false
    }
  }
}

extension RoomViewModel {
  func showSendFailure(_ message: TimelineMessage) {
    guard message.explainedFailure != nil, let transactionId = message.transactionId else { return }
    focus = nil
    sendFailureError = nil
    sendFailureId = transactionId
  }

  func isShowingSendFailure(of message: TimelineMessage) -> Bool {
    message.explainedFailure != nil && message.transactionId != nil
      && message.transactionId == sendFailureId
  }

  func closeSendFailure() {
    sendFailureId = nil
    sendFailureError = nil
  }

  func resolveSendFailure(_ resolution: SendResolution, of message: TimelineMessage) async {
    guard let transactionId = message.transactionId else { return }
    guard let failure = currentMessage(transactionId: transactionId)?.explainedFailure,
      Self.resolution(for: failure) == resolution
    else {
      if sendFailureId == transactionId {
        sendFailureError = localized(
          "The problem with this message changed, so nothing was sent. Check it again.")
      }
      return
    }
    sendFailureError = nil
    do {
      try await repository.resolve(transactionId: transactionId, action: resolution)
      if sendFailureId == transactionId { closeSendFailure() }
      showToast(localized("Sending again"))
    } catch {
      if sendFailureId == transactionId {
        sendFailureError = localized("Could not send the message.")
      }
    }
  }

  static func resolution(for failure: SendFailure) -> SendResolution? {
    switch failure {
    case .identityChanged(let userIds): .withdrawVerification(userIds: userIds)
    case .insecureDevices(let devices): .trustDevices(devices)
    case .network, .verifyThisDevice, .sessionExpired, .invalidMedia, .tooLong, .server: nil
    }
  }

  func sendAgain(_ message: TimelineMessage) async {
    closeSendFailure()
    await retry(message)
  }

  func deleteUnsent(_ message: TimelineMessage) async {
    closeSendFailure()
    await delete(message)
  }

  func verifyAfterSendFailure() {
    verifiesAfterSendFailure = true
    closeSendFailure()
  }

  func sendFailureDismissed() {
    guard verifiesAfterSendFailure else { return }
    verifiesAfterSendFailure = false
    onFixSession?()
  }

  private func currentMessage(transactionId: String) -> TimelineMessage? {
    guard case .loaded(let items) = state else { return nil }
    for item in items {
      if case .message(let message) = item.kind, message.transactionId == transactionId {
        return message
      }
    }
    return nil
  }

  func memberName(_ userId: String) -> String {
    members.first { $0.id == userId }?.displayName ?? userId
  }

  func namesOfAffected(by failure: SendFailure) -> [String] {
    switch failure {
    case .identityChanged(let userIds): userIds.map(memberName)
    case .insecureDevices(let devices): devices.keys.sorted().map(memberName)
    case .network, .verifyThisDevice, .sessionExpired, .invalidMedia, .tooLong, .server: []
    }
  }

  func sendFailureReason(_ failure: SendFailure, of message: TimelineMessage? = nil) -> String {
    let names = namesOfAffected(by: failure).formatted(.list(type: .and))
    return switch failure {
    case .network: localized("Waiting for network")
    case .identityChanged: localized("Not sent: identity changed for \(names)")
    case .insecureDevices: localized("Not sent: unverified devices for \(names)")
    case .verifyThisDevice: localized("Not sent: verify this device first")
    case .sessionExpired: localized("Not sent: your session expired")
    case .invalidMedia: localized("Not sent: the attachment can't be read")
    case .tooLong:
      message?.isText == false ? localized("Too large to send") : localized("Too long to send")
    case .server: localized("Not sent: something went wrong")
    }
  }
}
