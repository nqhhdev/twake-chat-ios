import Domain
import Foundation

struct MediaPreviewCache: Sendable {
  private static let lock = NSLock()

  let file: URL

  func read() -> Domain.MediaPreviewConfig? {
    Self.lock.withLock { stored() }
  }

  func write(_ config: Domain.MediaPreviewConfig) {
    Self.lock.withLock {
      guard stored() != config else { return }
      try? JSONEncoder().encode(config).write(to: file, options: .atomic)
    }
  }

  private func stored() -> Domain.MediaPreviewConfig? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(Domain.MediaPreviewConfig.self, from: data)
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var mediaPreviewCache: MediaPreviewCache {
    MediaPreviewCache(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "media-preview.json", directoryHint: .notDirectory))
  }
}
