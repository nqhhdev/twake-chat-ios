import DomainTestSupport
import Foundation
import Testing

struct OwnThreadTests {
  private struct Failure: Error {}

  @Test func theWorkRunsOffTheSharedPoolAndGivesItsValue() async throws {
    let label = try await onOwnThread {
      dispatchPrecondition(condition: .onQueue(.global()))
      return "done"
    }
    #expect(label == "done")
  }

  @Test func theErrorOfTheWorkIsThrown() async {
    await #expect(throws: Failure.self) { try await onOwnThread { throw Failure() } }
  }
}
