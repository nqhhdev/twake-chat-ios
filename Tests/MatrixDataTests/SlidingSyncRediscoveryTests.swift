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

  @Test func aServerThatNowHasSlidingSyncIsAppliedToTheNextRestore() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let stored = session("none")

    try await rediscovery(answering: supported).run(for: stored)

    let next = try rediscovery(answering: nil).applied(to: stored)
    #expect(next.slidingSyncVersion == "native")
    #expect(next.accessToken == "access")
    #expect(next.refreshToken == "refresh")
  }

  @Test(arguments: [nil, "<html>", "{}", #"{"versions":["v1.11"]}"#])
  func noAnswerWithSlidingSyncKeepsWhatIsStored(body: String?) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let stored = session("none")

    try await rediscovery(answering: body).run(for: stored)

    #expect(try rediscovery(answering: nil).applied(to: stored) == stored)
  }

  @Test(arguments: [nil, "native"])
  func aSessionWithSlidingSyncNeverAsksTheServer(version: String?) async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let rediscovery = SlidingSyncRediscovery(storeDirectory: directory) { _ in
      Issue.record("asked the server")
      return Data(#"{"versions":["v1.11"]}"#.utf8)
    }

    await rediscovery.run(for: session(version))

    #expect(rediscovery.applied(to: session(version)) == session(version))
  }

  @Test func theAnswerOfAnotherDeviceIsIgnored() async throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    try await rediscovery(answering: supported).run(for: session("none"))
    let other = session("none", device: "OTHER")

    #expect(try rediscovery(answering: nil).applied(to: other) == other)
  }
}
