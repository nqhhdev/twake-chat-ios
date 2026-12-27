import CoreGraphics
import SwiftUI
import Testing

@testable import Room

struct ListPositionTests {
  static let restore = ListTarget(id: 1, kind: .restore, rowId: "row")
  static let unread = ListTarget(id: 2, kind: .unread, rowId: "row")
  static let givenUp = ListTarget(id: 3, kind: .unread, rowId: "row", keepsStored: true)
  static let jump = ListTarget(id: 4, kind: .jump, rowId: "row")

  static let states: [ListPosition] = [
    .unplaced(mayWait: true), .unplaced(mayWait: false), .seeking, .target(restore),
    .target(unread), .target(givenUp), .newest(keepsStored: false), .newest(keepsStored: true),
    .reader,
  ]

  static let newest = ListPosition.newest(keepsStored: false)
  static let kept = ListPosition.newest(keepsStored: true)
  static let fresh = ListPosition.unplaced(mayWait: true)
  static let acted = ListPosition.unplaced(mayWait: false)

  static let table: [(ListEvent, [ListPosition])] = [
    (.opened, Array(repeating: fresh, count: 9)),
    (.target(jump), Array(repeating: .target(jump), count: 9)),
    (.newestChosen, Array(repeating: newest, count: 9)),
    (.dragged, Array(repeating: .reader, count: 9)),
    (.seek, [.seeking] + states.dropFirst()),
    (.placed(keepsStored: true), [kept, kept, kept] + states.dropFirst(3)),
    (
      .arrived(atBottom: false),
      [fresh, acted, .seeking, .reader, .reader, kept, newest, kept, .reader]
    ),
    (
      .arrived(atBottom: true),
      [fresh, acted, .seeking, newest, newest, kept, newest, kept, .reader]
    ),
    (
      .missed(hasSavedPlace: true),
      [fresh, acted, .seeking, kept, newest, kept, newest, kept, .reader]
    ),
    (
      .restedAtBottom,
      [fresh, acted, .seeking, .target(restore), .target(unread), .target(givenUp), newest, kept]
        + [newest]
    ),
    (
      .engaged(hasSavedPlace: true, isAtBottom: false),
      [acted, acted, kept, kept, .reader, kept, newest, kept, .reader]
    ),
    (
      .engaged(hasSavedPlace: false, isAtBottom: false),
      [acted, acted, newest, .reader, .reader, kept, newest, kept, .reader]
    ),
    (
      .engaged(hasSavedPlace: false, isAtBottom: true),
      [acted, acted, newest, newest, newest, kept, newest, kept, .reader]
    ),
  ]

  @Test func everyEventInEveryState() {
    for (event, expected) in Self.table {
      for (state, next) in zip(Self.states, expected) {
        #expect(state.after(event) == next, "\(event) in \(state)")
      }
      #expect(expected.count == Self.states.count, "\(event)")
    }
  }

  @Test func onlyTheNewestFollowsTheNewest() {
    for state in Self.states {
      let isNewest = state == Self.newest || state == Self.kept
      let follows = isNewest || state == Self.fresh || state == Self.acted
      #expect(state.allows(.searchEnded, isAtBottom: false) == isNewest)
      #expect(state.allows(.followNewest, isAtBottom: true) == follows)
      #expect(!state.allows(.followNewest, isAtBottom: false))
      #expect(state.allows(.keepPlace, isAtBottom: true) == (state.target == nil))
      #expect(state.allows(.returnWhenEmpty, isAtBottom: false) == (follows && state != .seeking))
      #expect(
        state.allows(.returnToMessages, isAtBottom: false)
          == (state == .reader || state == .seeking))
      #expect(state.allows(.target, isAtBottom: true) == (state.target != nil))
      #expect(state.allows(.readerAsked, isAtBottom: false))
    }
  }

  @Test func aDividerThatComesLateWithANewFirstRowIsNotLeftForTheNewest() {
    let jumped = ListPosition.seeking.after(.target(Self.unread))

    #expect(!ListPosition.seeking.allows(.followNewest, isAtBottom: true))
    #expect(!jumped.allows(.returnWhenEmpty, isAtBottom: false))
    #expect(!jumped.allows(.followNewest, isAtBottom: true))
    #expect(!jumped.after(.arrived(atBottom: false)).allows(.followNewest, isAtBottom: true))
  }

  @MainActor
  @Test func aRestAtTheBottomCountsWithATouchOrForAReaderWhoWasNotFollowing() {
    for state in Self.states {
      for phase in [ScrollPhase.idle, .interacting, .animating] {
        for isAtBottom in [true, false] {
          for touched in [true, false] {
            let rests = TimelineScroll.restsAtBottom(
              phase: phase, isAtBottom: isAtBottom, touched: touched, position: state)
            #expect(rests == (phase == .idle && isAtBottom && (touched || state == .reader)))
          }
        }
      }
    }
  }

  @Test func anEmptyScreenIsTriedAFewTimesAndTheLastGoesToTheNewest() {
    #expect(
      (1...4).map { EmptyScreenReturn.step(onTry: $0) }
        == [.toThePlace, .toThePlace, .toTheNewest, nil])
  }

  @Test func anEmptyViewGoesBackToTheRowThatWasShownLast() {
    let rows = VisibleRows()
    #expect(rows.rowToReturnTo(rows: ["a", "b"]) == "a")
    rows.viewport = CGRect(x: 0, y: 100, width: 400, height: 100)
    rows.frames["b"] = CGRect(x: 0, y: 100, width: 400, height: 100)
    rows.noteShown(rows.shownRows())
    rows.viewport = CGRect(x: 0, y: 900, width: 400, height: 100)
    rows.noteShown(rows.shownRows())

    #expect(rows.rowToReturnTo(rows: ["z", "a", "b", "c"]) == "b")
    #expect(rows.rowToReturnTo(rows: ["y", "z"]) == "y")
  }

  @Test func nothingIsSavedBeforeAReopenedChatPlacedItsList() {
    let reopened = Self.newest.after(.opened)

    #expect(!reopened.savesPlace)
    #expect(!reopened.after(.target(Self.restore)).savesPlace)
    #expect(reopened.after(.placed(keepsStored: false)).savesPlace)
  }
}
