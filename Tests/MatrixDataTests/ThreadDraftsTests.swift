import Foundation
import Testing

@testable import MatrixData

struct ThreadDraftsTests {
  @Test func savedThreadDraftsAreRememberedUntilEmptied() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let drafts = ThreadDrafts(file: file)
    let draft = ThreadDraft(roomId: "!a:example.org", threadRoot: "$root")

    drafts.record(draft, isSaved: true)
    drafts.record(draft, isSaved: true)
    #expect(ThreadDrafts(file: file).all() == [draft])

    drafts.record(draft, isSaved: false)
    #expect(ThreadDrafts(file: file).all().isEmpty)
  }
}
