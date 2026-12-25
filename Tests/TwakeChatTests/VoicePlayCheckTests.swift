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

  private func answers(
    event: (Int, String), ignored: String = "{}", membership: String = "join"
  ) -> [String: (Int, String)] {
    let me = ClientServerRequest.encode(Self.me)
    let room = "rooms/\(ClientServerRequest.encode(Self.roomId))"
    return [
      "/user/\(me)/account_data/m.ignored_user_list": (200, #"{"ignored_users":\#(ignored)}"#),
      "/\(room)/state/m.room.member/\(me)": (200, #"{"membership":"\#(membership)"}"#),
      "/\(room)/event/\(ClientServerRequest.encode(Self.eventId))": event,
    ]
  }

  private func answer(_ answers: [String: (Int, String)]) async throws -> VoicePlayability {
    var check = VoicePlayCheck(
      homeserver: try #require(URL(string: "https://matrix.example.org")), accessToken: "token",
      userId: Self.me)
    check.send = { request in
      let path = request.url?.path(percentEncoded: true) ?? ""
      let answer = answers.first { path.hasSuffix($0.key) }?.value
      return answer.map { ($0.0, Data($0.1.utf8)) }
    }
    return await check.answer(roomId: Self.roomId, eventId: Self.eventId, senderId: Self.sender)
  }

  @Test(
    arguments: [
      (200, present, VoicePlayability.playable),
      (200, redacted, .gone),
      (404, failure, .gone),
      (500, failure, .unreadable),
    ])
  func theServersAnswerForTheEventDecides(
    status: Int, body: String, expected: VoicePlayability
  ) async throws {
    #expect(try await answer(answers(event: (status, body))) == expected)
  }

  @Test func aBlockedSenderMayNotBePlayed() async throws {
    let served = answers(event: (200, Self.present), ignored: #"{"\#(Self.sender)":{}}"#)

    #expect(try await answer(served) == .gone)
  }

  @Test func aRoomThePersonLeftCannotBeRead() async throws {
    let served = answers(event: (200, Self.present), membership: "leave")

    #expect(try await answer(served) == .unreadable)
  }

  @Test func offlineCannotBeRead() async throws {
    let closed = try #require(URL(string: "http://127.0.0.1:1"))

    let check = VoicePlayCheck(homeserver: closed, accessToken: "token", userId: Self.me)

    let answer = await check.answer(
      roomId: Self.roomId, eventId: Self.eventId, senderId: Self.sender)

    #expect(answer == .unreadable)
  }
}
