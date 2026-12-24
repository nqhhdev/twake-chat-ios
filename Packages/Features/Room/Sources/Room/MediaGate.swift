import Domain
import Observation

enum MessageMediaAccess: Equatable {
  case shown
  case hiddenGif
  case blurred
  case pending
}

@MainActor @Observable
final class MediaGate {
  private(set) var settings: MediaPreviewConfig?
  var isPrivateRoom = false
  private(set) var revealed: Set<String> = []
  @ObservationIgnored private let repository: (any MediaPreviewRepository)?

  init(repository: (any MediaPreviewRepository)? = nil) {
    self.repository = repository
    if let repository {
      settings = repository.lastKnown()
    } else {
      settings = .standard
    }
  }

  var showsByPolicy: Bool {
    settings?.previews.showsMedia(inPrivateRoom: isPrivateRoom) ?? false
  }

  func allows(_ message: TimelineMessage) -> Bool {
    message.isOwn || showsByPolicy || message.media.map { revealed.contains($0.source) } == true
  }

  func access(of message: TimelineMessage, gifsOff: Bool) -> MessageMediaAccess {
    if RoomViewModel.isHiddenGif(message, gifsOff: gifsOff) { return .hiddenGif }
    guard message.media != nil, Self.isPreviewed(message.body), !allows(message) else {
      return .shown
    }
    return settings == nil ? .pending : .blurred
  }

  func reveal(_ messages: [TimelineMessage]) {
    revealed.formUnion(messages.compactMap(\.media?.source))
  }

  func hideRevealed() {
    revealed = []
  }

  func follow(joinRuleOf timeline: any TimelineRepository) async {
    guard let repository else { return }
    await loadPrivacy(from: timeline)
    for await new in await repository.changes() where new != settings {
      settings = new
      await loadPrivacy(from: timeline)
    }
  }

  func loadPrivacy(from timeline: any TimelineRepository) async {
    guard settings?.previews == .privateChats else { return }
    isPrivateRoom = await timeline.hasPrivateJoinRule()
  }

  nonisolated static func isPreviewed(_ body: TimelineMessage.Body) -> Bool {
    switch body {
    case .image, .video, .sticker: true
    default: false
    }
  }
}
