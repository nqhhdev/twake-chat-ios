import AppShared
import Foundation
import Testing

@testable import MatrixData

struct SlidingSyncRediscoveryTests {
  private let directory = FileManager.default.temporaryDirectory
    .appending(path: "SlidingSyncRediscoveryTests-\(UUID().uuidString)")

  private func session(_ version: String?, device: String = "DEVICE") -> StoredSession {
    StoredSession(
      userId: "@alice:example.org", deviceId: device,
      homeserverURL: URL(string: "https://matrix.example.org")!, accessToken: "access",
      refreshToken: "refresh", slidingSyncVersion: version)
  }

  private func rediscovery(answering body: String?) throws -> SlidingSyncRediscovery {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return SlidingSyncRediscovery(storeDirectory: directory) { url in
      #expect(url.absoluteString == "https://matrix.example.org/_matrix/client/versions")
      return body.map { Data($0.utf8) }
    }
  }

  private let supported =
    #"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true}}"#
  private let unsupported = #"{"versions":["v1.11"]}"#

  @Test func aChangedAnswerIsAppliedToTheNextRestore() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let stored = session("none")

    try await rediscovery(answering: supported).run(for: stored)

    let next = try rediscovery(answering: nil).applied(to: stored)
    #expect(next.slidingSyncVersion == "native")
    #expect(next.accessToken == "access")
    #expect(next.refreshToken == "refresh")

    try await rediscovery(answering: unsupported).run(for: stored)

    #expect(try rediscovery(answering: nil).applied(to: stored).slidingSyncVersion == "none")
  }

  @Test(arguments: [nil, "<html>", "{}"])
  func noUsableAnswerKeepsWhatIsStored(body: String?) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let stored = session("native")

    try await rediscovery(answering: body).run(for: stored)

    #expect(try rediscovery(answering: nil).applied(to: stored) == stored)
  }

  @Test func theAnswerOfAnotherDeviceIsIgnored() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try await rediscovery(answering: supported).run(for: session("none"))
    let other = session("none", device: "OTHER")

    #expect(try rediscovery(answering: nil).applied(to: other) == other)
  }
}
