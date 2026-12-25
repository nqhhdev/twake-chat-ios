import Foundation

/// A picture, video, voice message or file of a message, as the room screen needs it to load and show it. `source` is
/// opaque: MatrixData writes it and reads it back (ADR 0006). No field holds the media itself.
public struct MediaReference: Sendable, Equatable, Hashable {
  public let source: String
  /// The source of the server's own thumbnail, when the sender attached one.
  public let thumbnailSource: String?
  public let mimeType: String?
  public let size: Int?
  public let width: Int?
  public let height: Int?
  /// The sender's BlurHash of the picture (blurha.sh): a few colours to draw blurred while the media loads.
  public let blurhash: String?

  public init(
    source: String, thumbnailSource: String? = nil, mimeType: String? = nil, size: Int? = nil,
    width: Int? = nil,
    height: Int? = nil, blurhash: String? = nil
  ) {
    self.blurhash = blurhash
    self.source = source
    self.thumbnailSource = thumbnailSource
    self.mimeType = mimeType
    self.size = size
    self.width = width
    self.height = height
  }

  /// Height over width, or `nil` when the sender did not give the size.
  public var aspectRatio: Double? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return Double(height) / Double(width)
  }
}

public enum MediaError: Error, Sendable, Equatable {
  case notSignedIn
  case downloadFailed
}

public final class DownloadedMedia: @unchecked Sendable {
  public let url: URL
  private let retain: (any Sendable)?
  private let cleanup: URL?
  private let gate = NSLock()
  private var didDiscard = false

  public init(url: URL, retain: (any Sendable)? = nil, cleanup: URL? = nil) {
    self.url = url
    self.retain = retain
    self.cleanup = cleanup
  }

  public func discard() {
    gate.lock()
    let run = !didDiscard
    didDiscard = true
    gate.unlock()
    guard run else { return }
    if let cleanup,
      FileManager.default.fileExists(atPath: cleanup.path(percentEncoded: false))
    {
      try? FileManager.default.removeItem(at: cleanup)
    }
    if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
      try? FileManager.default.removeItem(at: url)
    }
  }

  deinit { discard() }
}

/// Loads a message's media from the homeserver (and decrypts it in an encrypted room). Implemented in MatrixData.
public protocol MediaRepository: Sendable {
  var outgoingDirectory: URL { get }
  /// A thumbnail at least `width` × `height` points, from the server or the sender's own thumbnail.
  func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError) -> Data
  /// The whole media.
  func content(_ media: MediaReference) async throws(MediaError) -> Data
  func file(_ media: MediaReference, filename: String) async throws(MediaError) -> DownloadedMedia
  /// The largest file the homeserver accepts, in bytes (`/_matrix/client/v1/media/config`); `nil` when unknown.
  func maxUploadSize() async -> Int?
  func hasFile(_ media: MediaReference) async -> Bool
}

extension MediaRepository {
  public func maxUploadSize() async -> Int? { nil }
  public func hasFile(_ media: MediaReference) async -> Bool { false }
}
