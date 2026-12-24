import Domain
import Foundation
import Testing

@testable import MatrixData

struct TimelineListTests {
  private typealias Diff = ListDiff<TimelineItem?>

  @Test(arguments: [1, 7, 42, 286, 2026] as [UInt64])
  func randomDiffsMatchAPlainRemapOfTheWholeList(_ seed: UInt64) {
    var generator = SeededGenerator(seed: seed)
    var source = Source()
    var list = TimelineList()
    var plain: [TimelineItem?] = []
    var shown: [TimelineItem] = []
    var indexed: [String: TimelineItem] = [:]
    var seenCases: Set<Int> = []

    for step in 0..<600 {
      var batch: [Diff] = []
      var carried: [TimelineItem] = []
      for _ in 0..<Int.random(in: 1...4, using: &generator) {
        let (kind, diff) = source.diff(on: plain, using: &generator)
        seenCases.insert(kind)
        carried += Self.values(of: diff)
        diff.apply(to: &plain)
        batch.append(diff)
      }
      let update = list.apply(batch)
      let expected = plain.compactMap { $0 }
      if let items = update.items {
        #expect(items != shown, "step \(step) published an unchanged list")
        shown = items
      }
      #expect(shown == expected, "step \(step)")
      #expect(update.changed.allSatisfy { carried.contains($0) }, "step \(step)")
      for item in update.changed { indexed[item.id] = item }
      #expect(expected.allSatisfy { indexed[$0.id] == $0 }, "step \(step)")
    }
    #expect(seenCases.count == 11)
  }

  @Test func aReceiptOnAThousandItemsPassesOneItem() {
    var list = TimelineList()
    let items = (0..<1000).map { Self.message("\($0)") }
    _ = list.apply([.append(items)])
    let update = list.apply([.set(index: 500, Self.message("500", readCount: 1))])
    #expect(update.changed.count == 1)
    #expect(update.items?[500] == Self.message("500", readCount: 1))
  }

  @Test func aBatchThatChangesNothingVisiblePublishesAndPassesNothing() {
    var list = TimelineList()
    let items = (0..<1000).map { Self.message("\($0)") }
    _ = list.apply([.append(items), .pushBack(nil)])
    let update = list.apply([
      .set(index: 3, Self.message("3")), .set(index: 1000, nil), .pushFront(nil), .popFront,
      .popBack, .remove(index: 5000), .truncate(length: 5000),
      .insert(index: 9000, Self.message("lost")),
    ])
    #expect(update.items == nil)
    #expect(update.changed.isEmpty)
  }

  @Test func receiptsReadMarkersSendStatesAndReactionsReachTheScreen() {
    var list = TimelineList()
    _ = list.apply([.append([Self.message("1", sendState: .sending), nil])])
    let changes = [
      Self.message("1"),
      Self.message("1", readCount: 2),
      Self.message("1", reactions: [.init(key: "👍", count: 1, includesOwn: false)]),
    ]
    for item in changes {
      #expect(list.apply([.set(index: 0, item)]).items == [item])
    }
    let marker = TimelineItem(id: "marker", kind: .readMarker)
    #expect(list.apply([.set(index: 1, marker)]).items == [changes[2], marker])
    #expect(list.apply([.remove(index: 1)]).items == [changes[2]])
  }

  @Test func anItemChangedTwiceInABatchIsPassedOnceWithItsLastValue() {
    var list = TimelineList()
    _ = list.apply([.append([Self.message("1")])])
    let update = list.apply([
      .set(index: 0, Self.message("1", text: "edited")),
      .set(index: 0, Self.message("1", text: "again")),
    ])
    #expect(update.changed == [Self.message("1", text: "again")])
  }

  @Test(arguments: [3, 99] as [UInt64])
  func randomReplacementsAmongHiddenItemsMatchAPlainRemap(_ seed: UInt64) {
    var generator = SeededGenerator(seed: seed)
    var plain: [TimelineItem?] = (0..<60).map { $0 % 3 == 0 ? nil : Self.message("\($0)") }
    var list = TimelineList()
    var shown = list.apply([.append(plain)]).items ?? []
    for step in 0..<400 {
      var batch: [Diff] = []
      for _ in 0..<Int.random(in: 1...12, using: &generator) {
        let index = Int.random(in: 0..<plain.count, using: &generator)
        let value: TimelineItem? =
          Int.random(in: 0..<10, using: &generator) == 0
          ? nil : Self.message("\(index)", readCount: Int.random(in: 0...1, using: &generator))
        plain[index] = value
        batch.append(.set(index: index, value))
      }
      if let items = list.apply(batch).items {
        #expect(items != shown, "step \(step) published an unchanged list")
        shown = items
      }
      #expect(shown == plain.compactMap { $0 }, "step \(step)")
    }
  }

  private static func values(of diff: Diff) -> [TimelineItem] {
    switch diff {
    case .append(let values), .reset(let values): values.compactMap { $0 }
    case .pushFront(let value), .pushBack(let value), .insert(_, let value), .set(_, let value):
      value.map { [$0] } ?? []
    case .clear, .popFront, .popBack, .remove, .truncate: []
    }
  }

  static func message(
    _ id: String, text: String = "hello", readCount: Int = 0,
    sendState: TimelineMessage.SendState = .sent, reactions: [TimelineMessage.Reaction] = []
  ) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: "$\(id)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: Date(timeIntervalSince1970: 1), body: .text(text), reactions: reactions,
          sendState: sendState, readCount: readCount)))
  }

  private struct Source {
    private var next = 0

    mutating func item(using generator: inout SeededGenerator) -> TimelineItem? {
      next += 1
      if Int.random(in: 0..<6, using: &generator) == 0 { return nil }
      return TimelineListTests.message("\(next)")
    }

    private mutating func replacement(
      for old: TimelineItem?, using generator: inout SeededGenerator
    ) -> TimelineItem? {
      guard let old, case .message = old.kind else { return item(using: &generator) }
      switch Int.random(in: 0..<4, using: &generator) {
      case 0: return old
      case 1: return TimelineListTests.message(old.id, readCount: 1)
      case 2: return nil
      default:
        next += 1
        return TimelineListTests.message(old.id, text: "edit \(next)")
      }
    }

    mutating func diff(on list: [TimelineItem?], using generator: inout SeededGenerator) -> (
      Int, Diff
    ) {
      let kind = Int.random(in: 0..<11, using: &generator)
      let index = Int.random(in: -1...list.count + 1, using: &generator)
      var values: [TimelineItem?] = []
      for _ in 0..<Int.random(in: 0...5, using: &generator) {
        values.append(item(using: &generator))
      }
      let diff: Diff =
        switch kind {
        case 0: .append(values)
        case 1: Int.random(in: 0..<4, using: &generator) == 0 ? .clear : .append(values)
        case 2: .pushFront(item(using: &generator))
        case 3: .pushBack(item(using: &generator))
        case 4: .popFront
        case 5: .popBack
        case 6: .insert(index: index, item(using: &generator))
        case 7:
          .set(
            index: index,
            replacement(for: list.indices.contains(index) ? list[index] : nil, using: &generator))
        case 8: .remove(index: index)
        case 9:
          .truncate(length: Int.random(in: max(0, list.count - 3)...list.count, using: &generator))
        default: .reset(list.shuffled(using: &generator) + values)
        }
      return (kind, diff)
    }
  }
}

struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
