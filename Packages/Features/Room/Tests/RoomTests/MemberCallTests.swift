import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct MemberCallTests {
  private let bob = RoomMember(id: "@bob:example.org", displayName: "Bob", membership: .joined)

  private func viewModel() -> RoomDetailsViewModel {
    RoomDetailsViewModel(
      roomId: "!r:example.org", repository: FakeRoomDetailsRepository(), onLeft: {},
      openDirectChat: { _ in true })
  }

  private func caller(
    people: Chats, available: @escaping @Sendable () async -> Bool = { true },
    start: @escaping @MainActor (PersonCall) -> Void = { _ in }
  ) -> PersonCaller {
    PersonCaller(
      ownUserId: "@me:example.org", people: people, callsAvailable: available,
      mayStart: { true }, start: start)
  }

  @Test func theNextActionClearsTheCallError() async {
    let viewModel = viewModel()

    await viewModel.call(bob, isVoice: true, with: caller(people: Chats(fails: true)))
    #expect(viewModel.errorMessage != nil)
    await viewModel.message(bob)

    #expect(viewModel.errorMessage == nil)
  }

  @Test func leavingTheProfileDuringTheWaitStartsNoCall() async {
    let viewModel = viewModel()
    let started = Started()
    let (gate, release) = AsyncStream<Void>.makeStream()
    let (waiting, arrived) = AsyncStream<Void>.makeStream()
    let caller = caller(
      people: Chats(fails: false),
      available: {
        arrived.finish()
        for await _ in gate {}
        return true
      }, start: { started.calls.append($0) })

    let call = Task { await viewModel.call(bob, isVoice: true, with: caller) }
    for await _ in waiting {}
    viewModel.cancelCall()
    release.finish()
    await call.value

    #expect(started.calls.isEmpty)
    #expect(viewModel.errorMessage == nil)
  }
}

@MainActor
private final class Started {
  var calls: [PersonCall] = []
}

private struct Chats: PeopleRepository {
  let fails: Bool

  func search(_ text: String) async throws(PeopleError) -> [Person] { [] }

  func directChat(with userId: String) async throws(PeopleError) -> String {
    if fails { throw .requestFailed }
    return "!dm"
  }

  func createGroup(name: String, inviting userIds: [String]) async throws(PeopleError) -> String {
    throw .requestFailed
  }
}
