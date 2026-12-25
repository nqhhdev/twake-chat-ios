import Domain
import Foundation

public struct VoiceTrack {
  let id: String
  let roomId: String
  let senderName: String
  let roomName: String
  var isOwn = false
  let load: @MainActor () async -> DownloadedMedia?
  var picture: @MainActor () async -> Data? = { nil }
  var playsOn: @MainActor () -> Bool = { false }
  var next: @MainActor (_ isPlayed: (String) -> Bool) -> VoiceTrack? = { _ in nil }
}

@MainActor
public protocol PlayedVoiceStore {
  func contains(_ id: String) -> Bool
  func insert(_ id: String)
}

final class SessionPlayedVoices: PlayedVoiceStore {
  private var ids: Set<String> = []

  func contains(_ id: String) -> Bool { ids.contains(id) }
  func insert(_ id: String) { ids.insert(id) }
}

enum VoiceQueue {
  static func id(of message: TimelineMessage) -> String? {
    message.eventId ?? message.transactionId
  }

  static func next(
    after id: String, in items: [TimelineItem], threadRootId: String?,
    isPlayed: (String) -> Bool
  ) -> TimelineMessage? {
    let messages = items.compactMap { item -> TimelineMessage? in
      guard case .message(let message) = item.kind else { return nil }
      return message
    }
    guard
      let index = messages.firstIndex(where: { $0.eventId == id || $0.transactionId == id })
    else { return nil }
    let scope = threadRootId ?? messages[index].threadRootId
    return messages[(index + 1)...].first { message in
      guard case .audio = message.body, message.voice != nil, message.media != nil,
        !message.isOwn, message.threadRootId == scope, let id = Self.id(of: message)
      else { return false }
      return !isPlayed(id)
    }
  }
}
