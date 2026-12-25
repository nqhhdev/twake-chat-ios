import Domain
import Testing

@testable import MatrixData

@Suite struct RoomMemberTallyTests {
  private let first = RoomMemberTally(joined: 2, invited: 0, levels: ["@a:example.org": 100])

  @Test func theSameCountsAndPowerLevelsAreNoMemberChange() {
    #expect(first.changes(since: nil) == [.info])
    #expect(first.changes(since: first) == [.info])
  }

  @Test func aNewCountOrPowerLevelIsAMemberChange() {
    let others = [
      RoomMemberTally(joined: 3, invited: 0, levels: first.levels),
      RoomMemberTally(joined: 2, invited: 1, levels: first.levels),
      RoomMemberTally(joined: 2, invited: 0, levels: ["@a:example.org": 50]),
    ]
    for next in others {
      #expect(next.changes(since: first) == [.members, .info])
    }
  }
}
