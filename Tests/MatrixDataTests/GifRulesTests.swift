import Domain
import Foundation
import Testing

@testable import MatrixData

struct GifRulesTests {
  private func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "gif-rules-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func anAnswerIsStillThereAfterARelaunchUntilForgotten() throws {
    let file = try folder().appending(path: "gif-rules.json")
    GifRules(file: file).remember(false, roomId: "!a")
    GifRules(file: file).remember(true, roomId: "!b")
    #expect(GifRules(file: file).remembered("!a") == false)
    #expect(GifRules(file: file).remembered("!b") == true)
    #expect(GifRules(file: file).remembered("!c") == nil)
    GifRules(file: file).forget()
    #expect(GifRules(file: file).remembered("!a") == nil)
  }

  @Test func aConnectionThatComesBackAsksAgain() async {
    let (changes, changesContinuation) = AsyncStream<Void>.makeStream()
    let (states, statesContinuation) = AsyncStream<SyncState>.makeStream()
    var signals = GifRuleSignals.merging(changes: changes, states: states).makeAsyncIterator()
    statesContinuation.yield(.running)
    statesContinuation.yield(.offline)
    statesContinuation.yield(.running)
    #expect(await signals.next() != nil)
    changesContinuation.yield()
    #expect(await signals.next() != nil)
    changesContinuation.finish()
    statesContinuation.finish()
  }
}
