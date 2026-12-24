import Domain
import Foundation
import MatrixRustSDK

struct MediaRetentionSettings: @unchecked Sendable {
  let defaults: UserDefaults

  func retention(for userId: String) -> MediaRetention {
    (defaults.object(forKey: Self.key(userId)) as? Int).flatMap(MediaRetention.init(rawValue:))
      ?? .standard
  }

  func save(_ retention: MediaRetention, for userId: String) {
    defaults.set(retention.rawValue, forKey: Self.key(userId))
  }

  func forget(_ userId: String) {
    defaults.removeObject(forKey: Self.key(userId))
  }

  static func policy(_ retention: MediaRetention) -> MediaRetentionPolicy {
    let day: TimeInterval = 24 * 60 * 60
    return MediaRetentionPolicy(
      maxCacheSize: 1024 * 1024 * 1024,
      maxFileSize: 100 * 1024 * 1024,
      lastAccessExpiry: retention.days.map { Double($0) * day },
      cleanupFrequency: day)
  }

  private static func key(_ userId: String) -> String { "mediaRetention.\(userId)" }
}
