import Testing

@testable import ChatList

struct TypingRangeTests {
  private let order = (0..<200).map { "!\($0)" }

  private func ids(_ range: ClosedRange<Int>) -> Set<String> {
    Set(range.map { "!\($0)" })
  }

  @Test func nothingShownFollowsNothing() {
    var range = TypingRange()
    #expect(range.rooms(in: order).isEmpty)
  }

  @Test func rowsComingOnScreenAreAlreadyFollowedAndFarOnesAreNot() {
    var range = TypingRange()
    for index in 50...57 { range.appeared("!\(index)") }

    #expect(range.rooms(in: order) == ids(40...67))
  }

  @Test func scrollingDropsWhatFellOutOfRange() {
    var range = TypingRange()
    range.appeared("!0")
    #expect(range.rooms(in: order) == ids(0...10))

    range.appeared("!100")
    range.disappeared("!0")

    #expect(range.rooms(in: order) == ids(90...110))
  }

  @Test func aCoveredListKeepsItsRangeAndTheOpenRoomIsAdded() {
    var range = TypingRange()
    range.appeared("!0")
    _ = range.rooms(in: order)

    range.disappeared("!0")
    range.openRoomId = "!150"

    #expect(range.rooms(in: order) == ids(0...10).union(["!150"]))
    range.openRoomId = nil
    #expect(range.rooms(in: order) == ids(0...10))
  }

  @Test func aRoomShownTwiceStaysUntilBothRowsAreGone() {
    var range = TypingRange()
    range.appeared("!5")
    range.appeared("!5")
    range.appeared("!100")
    range.disappeared("!5")

    #expect(range.rooms(in: order).contains("!5"))
  }

  @Test func aRoomOutsideTheOrderIsFollowedByItself() {
    var range = TypingRange()
    range.appeared("!other")

    #expect(range.rooms(in: []) == ["!other"])
  }
}
