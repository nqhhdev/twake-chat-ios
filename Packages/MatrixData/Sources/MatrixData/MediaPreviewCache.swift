import Domain
import Foundation

struct MediaPreviewCache: Sendable {
  private static let lock = NSLock()

  let file: URL

  func read() -> MediaPreviewConfig? {
    Self.lock.withLock { stored() }
  }

  func write(_ config: MediaPreviewConfig) {
    Self.lock.withLock {
      guard stored() != config else { return }
      try? JSONEncoder().encode(config).write(to: file, options: .atomic)
    }
  }

  private func stored() -> MediaPreviewConfig? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(MediaPreviewConfig.self, from: data)
  }
}

extension MatrixAuthenticationRepository {
  nonisolated var mediaPreviewCache: MediaPreviewCache {
    MediaPreviewCache(
      file: messageIndexURL.deletingLastPathComponent()
        .appending(path: "media-preview.json", directoryHint: .notDirectory))
  }
}
