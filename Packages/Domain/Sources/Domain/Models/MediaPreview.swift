public enum MediaPreviews: String, Sendable, Equatable, CaseIterable, Codable {
  case always, privateChats, never

  public func showsMedia(inPrivateRoom isPrivate: Bool) -> Bool {
    switch self {
    case .always: true
    case .privateChats: isPrivate
    case .never: false
    }
  }
}

public struct MediaPreviewConfig: Sendable, Equatable, Codable {
  public var previews: MediaPreviews
  public var showsInviteAvatars: Bool

  public init(previews: MediaPreviews = .always, showsInviteAvatars: Bool = true) {
    self.previews = previews
    self.showsInviteAvatars = showsInviteAvatars
  }

  public static let standard = MediaPreviewConfig()
}
