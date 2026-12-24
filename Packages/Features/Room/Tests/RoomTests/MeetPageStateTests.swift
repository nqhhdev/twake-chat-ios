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

  @Test(arguments: [
    "https://meet.example.org/login",
    "https://meet.example.org/auth/realms/twake/protocol/openid-connect/auth",
    "https://meet.example.org/idp/start?client_id=meet&response_type=code",
  ])
  func signingInOnTheMeetOriginDoesNotEndTheCall(_ page: String) throws {
    let state = MeetPageState(room: room, base: base)
    #expect(state.settled(room) == .joined)
    #expect(state.settled(try #require(URL(string: page))) == .none)
    #expect(state.settled(base) == .none)
    #expect(state.settled(room) == .joined)
  }

  @Test(arguments: [401, 403])
  func aSignInFormRefusedByTheProviderStaysVisible(status: Int) {
    let state = MeetPageState(room: room, base: base)
    state.responded(status: status, url: provider)
    #expect(!state.hasFailed)
  }

  @Test(arguments: [(403, "meet"), (401, "meet"), (500, "meet"), (500, "provider")])
  func aRefusedPageShowsTheErrorUntilRetried(status: Int, origin: String) {
    let state = MeetPageState(room: room, base: base)
    state.responded(status: status, url: origin == "meet" ? room : provider)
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
