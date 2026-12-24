import Foundation
import Testing

@testable import Room

@MainActor
struct MeetPageStateTests {
  private let room = URL(string: "https://meet.example.org/abc-defg-hij")!
  private let base = URL(string: "https://meet.example.org")!
  private let feedback = URL(string: "https://meet.example.org/feedback")!
  private let provider = URL(string: "https://sso.example.org/login")!

  @Test func eachAccountHasItsOwnWebStore() {
    let first = MeetWebData.identifier(userId: "@alice:example.org")
    #expect(first == MeetWebData.identifier(userId: "@alice:example.org"))
    #expect(first != MeetWebData.identifier(userId: "@bob:example.org"))
  }

  @Test func leavingByAPageLoadEndsTheCall() {
    let state = MeetPageState(room: room, base: base)
    #expect(state.settled(room) == .joined)
    #expect(state.settled(feedback) == .left)
  }

  @Test func signingInFromTheRoomDoesNotEndTheCall() {
    let state = MeetPageState(room: room, base: base)
    #expect(state.settled(room) == .joined)
    #expect(state.settled(provider) == .none)
    #expect(state.isAway)
    #expect(state.settled(base) == .none)
    #expect(state.settled(room) == .joined)
    #expect(!state.isAway)
  }

  @Test(arguments: [403, 500])
  func aRefusedPageShowsTheErrorUntilRetried(status: Int) {
    let state = MeetPageState(room: room, base: base)
    state.responded(status: status)
    #expect(state.settled(provider) == .none)
    #expect(state.hasFailed)
    state.retry()
    #expect(!state.hasFailed)
    #expect(state.attempt == 1)
  }

  @Test func onlyARealLoadFailureShowsTheError() {
    let state = MeetPageState(room: room, base: base)
    state.failed(URLError(.cancelled))
    state.failed(NSError(domain: "WebKitErrorDomain", code: 102))
    #expect(!state.hasFailed)
    state.failed(URLError(.notConnectedToInternet))
    #expect(state.hasFailed)
  }
}
