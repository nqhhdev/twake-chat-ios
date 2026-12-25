import AppShared
import Domain
import Foundation
import Testing

@testable import TwakeChat

struct MediaQualityDefaultsTests {
  @Test(arguments: [
    (String?.none, MediaQuality.optimised), ("original", .original), ("huge", .optimised),
  ])
  func anUnknownStoredValueMeansOptimised(stored: String?, quality: MediaQuality) {
    let name = "media-329-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: name) }
    let shared = SharedMediaDownload(suiteName: name)
    if let stored { shared.recordQuality(stored) }

    #expect(MediaDownloadDefaults(shared: shared).loadQuality() == quality)
  }
}
