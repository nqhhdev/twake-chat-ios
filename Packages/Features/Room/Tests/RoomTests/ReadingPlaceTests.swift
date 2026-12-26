import CoreGraphics
import Testing

@testable import Room

struct ReadingPlaceTests {
  private let old = ["a", "b", "c", "d"]
  private let new = ["x", "y", "a", "b", "c", "d"]

  private func rows(top: CGFloat, height: CGFloat = 100) -> VisibleRows {
    let rows = VisibleRows()
    rows.viewport = CGRect(x: 0, y: top, width: 400, height: 600)
    rows.ids = Set(old)
    for (index, id) in old.enumerated() {
      rows.frames[id] = CGRect(x: 0, y: CGFloat(index) * height, width: 400, height: height)
    }
    return rows
  }

  private func place(_ rows: VisibleRows, new: [String]? = nil) -> ReadingPlace? {
    rows.readingPlace(messages: new ?? self.new, old: old, new: new ?? self.new)
  }

  @Test func theTopmostMessageKeepsItsDistanceFromTheTop() {
    #expect(place(rows(top: 50)) == ReadingPlace(rowId: "b", anchorY: 0.1))
  }

  @Test func aMessageRestingBelowTheTopKeepsThatDistance() {
    #expect(place(rows(top: -250)) == ReadingPlace(rowId: "b", anchorY: 0.7))
  }

  @Test func theOldestMessageIsKeptOnlyWhenNoOtherFits() {
    let rows = rows(top: 0, height: 700)

    #expect(place(rows) == ReadingPlace(rowId: "a", anchorY: 0))
  }

  @Test func aRowTallerThanTheScreenKeepsItsCutOffPlace() {
    let rows = rows(top: 800, height: 700)

    #expect(place(rows) == ReadingPlace(rowId: "b", anchorY: 1))
  }

  @Test(arguments: [-40.0, 0, 30, 4000])
  func theAnchorStaysWithinTheViewportForARowAboutAsTall(distance: CGFloat) {
    for height in [599.5, 600, 601] {
      let anchor = VisibleRows.anchorY(distance: distance, rowHeight: height, viewportHeight: 600)
      #expect((0...1).contains(anchor))
    }
  }

  @Test func aRowCutOffAtTheTopWithNoOtherIsAnchoredAtTheTop() {
    let rows = rows(top: 50)
    rows.ids = ["a"]

    #expect(place(rows)?.anchorY == 0)
  }

  @Test func theSavedPlaceIsTheFirstRowThatStartsOnTheScreenAndItsDistance() {
    let saved = rows(top: 90).placeToSave(messages: old)

    #expect(saved?.rowId == "b")
    #expect(saved?.offset == 10)
  }

  @Test func aRowThatCoversTheScreenIsSavedWithItsNegativeDistance() {
    let saved = rows(top: 800, height: 700).placeToSave(messages: old)

    #expect(saved?.rowId == "b")
    #expect(saved?.offset == -100)
  }

  @Test func aRowTallerThanTheScreenIsSavedOverTheRowThatStartsBelowIt() {
    let rows = rows(top: 600)
    rows.frames["b"] = CGRect(x: 0, y: 0, width: 400, height: 900)
    rows.frames["a"] = nil
    rows.frames["c"] = CGRect(x: 0, y: 900, width: 400, height: 100)

    let saved = rows.placeToSave(messages: old)

    #expect(saved?.rowId == "b")
    #expect(saved?.offset == -600)
    #expect(
      VisibleRows.restoreAnchorY(distance: -600, rowHeight: 900, viewportHeight: 600) == 2)
    #expect(VisibleRows.restoreAnchorY(distance: 40, rowHeight: 900, viewportHeight: 600) == 0)
    #expect(VisibleRows.restoreAnchorY(distance: 250, rowHeight: 100, viewportHeight: 600) == 0.5)
  }

  @Test func rowsOffTheScreenAndRowsNoLongerShownAreNotThePlace() {
    let rows = rows(top: 150)
    rows.ids = ["c", "d"]

    #expect(rows.onScreen(old) == ["c", "d"])
    rows.ids = Set(old)
    #expect(rows.onScreen(old) == ["b", "c", "d"])
  }

  @Test func aMessageThatLeftTheListGivesItsPlaceToTheNextOne() {
    #expect(place(rows(top: 100), new: ["x", "y", "a", "c", "d"])?.rowId == "c")
  }

  @Test func newMessagesBelowMoveNothing() {
    #expect(place(rows(top: 50), new: old + ["e"]) == nil)
  }
}
