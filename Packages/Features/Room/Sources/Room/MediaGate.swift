import Domain
import Observation

enum MessageMediaAccess: Equatable {
  case shown
  case hiddenGif
  case blurred
}

@MainActor @Observable
final class MediaGate {
  private(set) var settings: MediaPreviewConfig
  var isPrivateRoom = false
  private(set) var revealed: Set<String> = []
  @ObservationIgnored private let repository: (any MediaPreviewRepository)?

  init(repository: (any MediaPreviewRepository)? = nil) {
    self.repository = repository
    settings = repository?.lastKnown() ?? .standard
  }

  var showsByPolicy: Bool { settings.previews.showsMedia(inPrivateRoom: isPrivateRoom) }

  func allows(_ message: TimelineMessage) -> Bool {
    message.isOwn || showsByPolicy || message.media.map { revealed.contains($0.source) } == true
  }

  func access(of message: TimelineMessage, gifsOff: Bool) -> MessageMediaAccess {
    if RoomViewModel.isHiddenGif(message, gifsOff: gifsOff) { return .hiddenGif }
    guard message.media != nil, Self.isPreviewed(message.body), !allows(message) else {
      return .shown
    }
    return .blurred
  }

  func reveal(_ messages: [TimelineMessage]) {
    revealed.formUnion(messages.compactMap(\.media?.source))
  }

  func hideRevealed() {
    revealed = []
  }

  func follow() async {
    guard let repository else { return }
    for await new in await repository.changes() where new != settings {
      settings = new
    }
  }

  nonisolated static func isPreviewed(_ body: TimelineMessage.Body) -> Bool {
    switch body {
    case .image, .video, .sticker: true
    default: false
    }
  }
}
