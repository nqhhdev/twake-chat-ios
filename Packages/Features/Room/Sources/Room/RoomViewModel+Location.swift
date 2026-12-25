import Domain
import Foundation

extension RoomViewModel {
  public func send(location: LocationShare) async {
    guard canSendMessages else { return }
    beginSend()
    defer { endSend() }
    errorMessage = nil
    let reply = takeReply()
    returnToLiveForSend()
    sendCount += 1
    do {
      await SendTurns.pass(roomId)
      try await repository.sendLocation(location, replyTo: Self.eventId(of: reply))
    } catch {
      if let reply, composerMode == .new { composerMode = reply }
      errorMessage = Self.sendFailure(
        error, else: localized("Could not send the location. Please try again."))
    }
  }
}
