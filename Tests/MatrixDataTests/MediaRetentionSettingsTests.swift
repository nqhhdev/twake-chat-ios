import Domain
import Foundation
import Testing

@testable import MatrixData

struct MediaRetentionSettingsTests {
  private let suite = "media-retention-\(UUID().uuidString)"

  private func settings() throws -> MediaRetentionSettings {
    MediaRetentionSettings(defaults: try #require(UserDefaults(suiteName: suite)))
  }

  @Test(arguments: [
    (MediaRetention.week, 604_800.0), (.month, 2_592_000), (.quarter, 7_776_000),
  ])
  func thePolicyFollowsTheChoice(retention: MediaRetention, seconds: Double) {
    let policy = MediaRetentionSettings.policy(retention)

    #expect(policy.lastAccessExpiry == seconds)
    #expect(policy.maxCacheSize == 1_073_741_824)
    #expect(policy.maxFileSize == 104_857_600)
    #expect(policy.cleanupFrequency == 86_400)
  }

  @Test func foreverKeepsTheSizeLimits() {
    let policy = MediaRetentionSettings.policy(.forever)

    #expect(policy.lastAccessExpiry == nil)
    #expect(policy.maxCacheSize == 1_073_741_824)
    #expect(policy.maxFileSize == 104_857_600)
  }

  @Test func eachAccountHasItsOwnChoice() throws {
    let settings = try settings()
    defer { settings.defaults.removePersistentDomain(forName: suite) }
    #expect(settings.retention(for: "@alice:example.org") == .month)

    settings.save(.week, for: "@alice:example.org")
    settings.save(.forever, for: "@bob:example.org")

    #expect(settings.retention(for: "@alice:example.org") == .week)
    #expect(settings.retention(for: "@bob:example.org") == .forever)

    settings.forget("@alice:example.org")

    #expect(settings.retention(for: "@alice:example.org") == .month)
    #expect(settings.retention(for: "@bob:example.org") == .forever)
  }
}
