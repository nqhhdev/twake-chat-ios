import Foundation
import Testing

@testable import AppShared

struct SharedMediaDownloadTests {
  private let request = URLRequest(url: URL(string: "https://example.org/picture")!)

  private func limited(_ value: String?) throws -> URLRequest? {
    let name = "media-359-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: name) }
    let shared = SharedMediaDownload(suiteName: name)
    if let value { shared.record(value) }
    #expect(shared.value == value)
    return shared.limit(request)
  }

  @Test func theMediaQualityIsKeptApartFromTheDownloadChoice() {
    let name = "media-329-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: name) }
    let shared = SharedMediaDownload(suiteName: name)
    #expect(shared.quality == nil)

    shared.recordQuality("original")

    #expect(SharedMediaDownload(suiteName: name).quality == "original")
    #expect(shared.value == nil)
  }

  @Test(arguments: [String?.none, "wifiAndCellular"])
  func aPictureStaysOffLowDataModeButMayUseCellular(value: String?) throws {
    let limited = try #require(try limited(value))
    #expect(!limited.allowsConstrainedNetworkAccess)
    #expect(limited.allowsExpensiveNetworkAccess)
  }

  @Test func wifiOnlyAlsoStaysOffCellular() throws {
    let limited = try #require(try limited("wifiOnly"))
    #expect(!limited.allowsConstrainedNetworkAccess)
    #expect(!limited.allowsExpensiveNetworkAccess)
  }

  @Test func neverAsksForNoPicture() throws {
    #expect(try limited("never") == nil)
  }
}
