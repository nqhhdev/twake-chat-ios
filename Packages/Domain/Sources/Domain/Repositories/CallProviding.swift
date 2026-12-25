import Foundation

public struct CallProviderUpdate: Sendable, Equatable {
  public let handle: String
  public let title: String
  public let hasVideo: Bool

  public init(handle: String, title: String, hasVideo: Bool) {
    self.handle = handle
    self.title = title
    self.hasVideo = hasVideo
  }
}

@MainActor
public protocol CallProviderEvents: AnyObject {
  func providerStarted(video: Bool)
  func providerAnswered(_ id: UUID)
  func providerEnded(_ id: UUID)
  func providerMuted(_ muted: Bool)
  func providerActivatedAudio()
  func providerDeactivatedAudio()
  func providerReset()
}

@MainActor
public protocol CallProviding: AnyObject {
  var events: (any CallProviderEvents)? { get set }
  func reportIncoming(_ id: UUID, update: CallProviderUpdate?) async throws
  func reportUpdated(_ id: UUID, update: CallProviderUpdate)
  func reportStartedConnecting(_ id: UUID)
  func reportConnected(_ id: UUID)
  func reportEnded(_ id: UUID, reason: CallRingEnd)
  func requestStart(_ id: UUID, update: CallProviderUpdate) async throws
  func requestEnd(_ id: UUID) async throws
  func requestMuted(_ id: UUID, muted: Bool) async throws
  func setListsCallsInRecents(_ lists: Bool)
}
