import Foundation

public protocol MeetCallRepository: Sendable {
  func meetBaseURL() async -> URL?

  func accountUserId() async -> String?

  /// Makes a new call link on `base` and posts it in the room as a text message (`text` followed by the link, the
  /// link again under `call_url`). Returns the link.
  func startCall(inRoom roomId: String, base: URL, text: String) async throws(MeetCallError) -> URL
}

public enum MeetCallError: Error, Sendable, Equatable {
  /// The user is no longer in the room; nothing was posted.
  case notJoined
  /// Meet did not make a room, or the message could not be sent.
  case failed
  case notEncrypted
}
