import Testing

@testable import Room

struct RestoreScrollTests {
  @Test func aRowThatNeverShowsIsScrolledToOnceMoreAndThenGivenUp() {
    var restore = RestoreScroll()

    let actions = (1...RestoreScroll.checksBeforeGivingUp).map { _ in
      restore.next(isShown: false)
    }

    #expect(actions.filter { $0 == .scrollAgain }.count == 1)
    #expect(actions[RestoreScroll.checksBeforeRetry - 1] == .scrollAgain)
    #expect(actions.last == .giveUp)
    #expect(actions.dropLast().allSatisfy { $0 == .wait || $0 == .scrollAgain })
  }

  @Test func aRowThatShowsLaterIsPlacedThen() {
    var restore = RestoreScroll()
    for _ in 0..<8 { _ = restore.next(isShown: false) }

    #expect(restore.next(isShown: true) == .place)
  }
}
