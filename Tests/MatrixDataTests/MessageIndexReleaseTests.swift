import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

private final class WeakIndex {
  weak var value: MessageIndex?
}

struct MessageIndexReleaseTests {
  @Test func aClosedIndexIsFreed() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "message-index-release-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let freed = WeakIndex()
    do {
      let location = MessageIndex.Location(
        userId: "@me:example.org", url: folder.appending(path: "index.sqlite3"))
      let index = MessageIndex(location: { location })
      freed.value = index
      await index.record([
        MessageIndex.Entry(
          eventId: "$1", roomId: "!a", senderId: "@bob:example.org", senderName: "Bob",
          date: Date(timeIntervalSince1970: 1), text: "lunch")
      ])
      #expect(await index.isOpen)
      await index.close()
      #expect(await index.isOpen == false)
    }
    await waitUntil { freed.value == nil }
  }
}
