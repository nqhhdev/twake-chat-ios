import Testing

@testable import MatrixData

struct DebugLogTests {
  private struct Failure: Error {
    let content: String
  }

  @Test func aFailureIsSummedUpByItsOperationAndErrorTypeOnly() {
    #expect(
      DebugLog.summary("send", Failure(content: "secret message")) == "send failed: Failure")
  }
}
