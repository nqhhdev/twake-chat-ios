import Domain
import PeopleTestSupport
import Testing

@testable import People

@MainActor
@Suite struct PersonCallTests {
  private let alice = Person(id: "@alice:example.org", displayName: "Alice")

  @MainActor private final class Started {
    var calls: [PersonCall] = []
  }

  @Test func aFailedCallShowsTheNewChatErrorAndStartsNothing() async {
    let people = FakePeopleRepository()
    people.fails = true
    let started = Started()
    let caller = PersonCaller(
      ownUserId: "@me:example.org", people: people, callsAvailable: { true },
      mayStart: { true }, start: { started.calls.append($0) })
    let viewModel = PeopleSearchViewModel(mode: .direct, repository: people, onOpen: { _, _ in })

    await viewModel.call(alice, isVoice: true, with: caller)

    #expect(viewModel.errorMessage != nil)
    #expect(!viewModel.isCreating)
    #expect(started.calls.isEmpty)
  }

  @Test func leavingDuringTheWaitStartsNoCall() async {
    let people = FakePeopleRepository()
    let started = Started()
    let (gate, release) = AsyncStream<Void>.makeStream()
    let (waiting, arrived) = AsyncStream<Void>.makeStream()
    let caller = PersonCaller(
      ownUserId: "@me:example.org", people: people,
      callsAvailable: {
        arrived.finish()
        for await _ in gate {}
        return true
      }, mayStart: { true }, start: { started.calls.append($0) })
    let viewModel = PeopleSearchViewModel(mode: .direct, repository: people, onOpen: { _, _ in })

    let call = Task { await viewModel.call(alice, isVoice: true, with: caller) }
    for await _ in waiting {}
    viewModel.cancelCall()
    release.finish()
    await call.value

    #expect(started.calls.isEmpty)
    #expect(viewModel.errorMessage == nil)
  }
}
