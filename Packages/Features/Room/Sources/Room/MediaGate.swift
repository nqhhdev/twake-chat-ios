import Domain
import Foundation
import Observation

enum MessageMediaAccess: Equatable {
  case shown
  case needsDownload
  case hiddenGif
  case blurred
  case pending

  var isPermitted: Bool { self == .shown || self == .needsDownload }
}

@MainActor @Observable
final class MediaGate {
  private(set) var settings: MediaPreviewConfig?
  var isPrivateRoom = false
  private(set) var revealed: Set<String> = []
  private(set) var network: NetworkPolicy
  private var requested: Set<String> = []
  @ObservationIgnored private let repository: (any MediaPreviewRepository)?
  @ObservationIgnored private let dataSaver: DataSaver?

  static let ownMediaAge: TimeInterval = 600

  init(repository: (any MediaPreviewRepository)? = nil, dataSaver: DataSaver? = nil) {
    self.repository = repository
    self.dataSaver = dataSaver
    network = dataSaver?.policy ?? NetworkPolicy()
    if let repository {
      settings = repository.lastKnown()
    } else {
      settings = .standard
    }
  }

  var sendQuality: MediaQuality { dataSaver?.sendQuality ?? .optimised }

  var downloadsNow: Bool { (dataSaver?.policy ?? network).downloadsMedia }

  var showsByPolicy: Bool {
    settings?.previews.showsMedia(inPrivateRoom: isPrivateRoom) ?? false
  }

  func allows(_ message: TimelineMessage) -> Bool {
    message.isOwn || showsByPolicy || message.media.map { revealed.contains($0.source) } == true
  }

  func downloads(_ message: TimelineMessage, now: Date = Date()) -> Bool {
    guard !network.downloadsMedia, let source = message.media?.source else { return true }
    if message.isOwn && now.timeIntervalSince(message.date) < Self.ownMediaAge { return true }
    return requested.contains(source) || dataSaver?.isKept(source) == true
  }

  func keep(_ source: String) {
    dataSaver?.keep(source)
  }

  func download(_ messages: [TimelineMessage]) {
    let sources = messages.compactMap(\.media?.source)
    for source in sources { dataSaver?.keep(source) }
    requested.formUnion(sources)
  }

  func access(of message: TimelineMessage, gifsOff: Bool) -> MessageMediaAccess {
    if RoomViewModel.isHiddenGif(message, gifsOff: gifsOff) { return .hiddenGif }
    guard message.media != nil, Self.isPreviewed(message.body) else { return .shown }
    guard allows(message) else { return settings == nil ? .pending : .blurred }
    return downloads(message) ? .shown : .needsDownload
  }

  func reveal(_ messages: [TimelineMessage]) {
    revealed.formUnion(messages.compactMap(\.media?.source))
    download(messages)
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

  func followNetwork() async {
    guard let dataSaver else { return }
    for await policy in dataSaver.changes() where policy != network {
      network = policy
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
