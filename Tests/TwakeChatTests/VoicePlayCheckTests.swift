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
    let api = "https://matrix.example.org/_matrix/client/v3"
    let me = "%40alice%3Aexample%2Eorg"
    let room = "\(api)/rooms/%21news%3Aexample%2Eorg"
    return [
      "\(api)/user/\(me)/account_data/m.ignored_user_list": (
        200, #"{"ignored_users":\#(ignored)}"#
      ),
      "\(room)/state/m.room.member/\(me)": (200, #"{"membership":"\#(membership)"}"#),
      "\(room)/event/%24voice": event,
    ]
  }

  private func answer(_ answers: [String: (Int, String)]) async throws -> VoicePlayability {
    var check = VoicePlayCheck(
      homeserver: try #require(URL(string: "https://matrix.example.org")), accessToken: "token",
      userId: Self.me)
    check.send = { request in
      let url = request.url?.absoluteString ?? ""
      #expect(request.httpMethod == "GET")
      #expect(answers.keys.contains(url))
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
      #expect(request.timeoutInterval == 15)
      return answers[url].map { ($0.0, Data($0.1.utf8)) }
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

  private func overStub(_ path: String) async throws -> (Int, Data)? {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubbedServer.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let url = try #require(URL(string: "https://matrix.example.org/\(path)"))
    return await VoicePlayCheck.overNetwork(URLRequest(url: url), session: session)
  }

  @Test(arguments: [200, 404])
  func theNetworkAnswerKeepsItsStatusAndBody(status: Int) async throws {
    let answer = try #require(try await overStub("\(status)"))

    #expect(answer.0 == status)
    #expect(answer.1 == Data("body \(status)".utf8))
  }

  @Test func aTransportErrorGivesNoAnswer() async throws {
    #expect(try await overStub("offline")?.0 == nil)
  }
}

private final class StubbedServer: URLProtocol {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let status = Int(url.lastPathComponent),
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("body \(status)".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
