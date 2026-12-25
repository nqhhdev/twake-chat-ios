import Domain
import Foundation
import Testing

@testable import MatrixData

struct VoicePlayCheckTests {
  private static let roomId = "!news:example.org"
  private static let eventId = "$voice"
  private static let me = "@alice:example.org"
  private static let sender = "@bob:example.org"

  private static let present = #"{"type":"m.room.message","content":{"msgtype":"m.audio"}}"#
  private static let redacted =
    #"{"type":"m.room.message","content":{},"unsigned":{"redacted_because":{}}}"#
  private static let failure = #"{"errcode":"M_UNKNOWN","error":"No"}"#

  private func server(
    event: (status: String, body: String), ignored: String = "{}", membership: String = "join"
  ) throws -> FakeHomeserver {
    let me = ClientServerRequest.encode(Self.me)
    let room = "rooms/\(ClientServerRequest.encode(Self.roomId))"
    return try FakeHomeserver(responses: [
      "/user/\(me)/account_data/m.ignored_user_list": (
        status: "200 OK", body: #"{"ignored_users":\#(ignored)}"#
      ),
      "/\(room)/state/m.room.member/\(me)": (
        status: "200 OK", body: #"{"membership":"\#(membership)"}"#
      ),
      "/\(room)/event/\(ClientServerRequest.encode(Self.eventId))": event,
    ])
  }

  private func answer(_ homeserver: URL) async -> VoicePlayability {
    await VoicePlayCheck(homeserver: homeserver, accessToken: "token", userId: Self.me)
      .answer(roomId: Self.roomId, eventId: Self.eventId, senderId: Self.sender)
  }

  @Test(
    arguments: [
      ("200 OK", present, VoicePlayability.playable),
      ("200 OK", redacted, .gone),
      ("404 Not Found", failure, .gone),
      ("500 Internal Server Error", failure, .unreadable),
    ])
  func theServersAnswerForTheEventDecides(
    status: String, body: String, expected: VoicePlayability
  ) async throws {
    let server = try server(event: (status: status, body: body))
    defer { server.stop() }

    #expect(await answer(server.url) == expected)
  }

  @Test func aBlockedSenderMayNotBePlayed() async throws {
    let server = try server(
      event: (status: "200 OK", body: Self.present), ignored: #"{"\#(Self.sender)":{}}"#)
    defer { server.stop() }

    #expect(await answer(server.url) == .gone)
  }

  @Test func aRoomThePersonLeftCannotBeRead() async throws {
    let server = try server(event: (status: "200 OK", body: Self.present), membership: "leave")
    defer { server.stop() }

    #expect(await answer(server.url) == .unreadable)
  }

  @Test func offlineCannotBeRead() async throws {
    let closed = try #require(URL(string: "http://127.0.0.1:1"))

    #expect(await answer(closed) == .unreadable)
  }
}
