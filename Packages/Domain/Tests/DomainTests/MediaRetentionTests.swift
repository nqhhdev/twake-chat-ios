import Testing

@testable import Domain

struct MediaRetentionTests {
  @Test func theChoicesAreSevenThirtyNinetyDaysAndForever() {
    #expect(MediaRetention.allCases.map(\.days) == [7, 30, 90, nil])
  }

  @Test func mediaIsKeptThirtyDaysUnlessChosenOtherwise() {
    #expect(MediaRetention.standard == .month)
  }
}
