import Domain
import Foundation
import Testing
import os

@testable import MatrixData

@Suite(.serialized)
struct SpaceChannelRequestTests {
  final class Server: URLProtocol {
    struct State {
      var asked: [String] = []
      var paths: [String] = []
      var bodies: [String: Data] = [:]
      var answers: [String: (Int, String)] = [:]
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      guard let url = request.url else { return }
      let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
      let name = "\(request.httpMethod ?? "") \(url.lastPathComponent)"
      let answer = Self.state.withLock { state in
        state.asked.append(name)
        state.paths.append(url.path(percentEncoded: true))
        if let body { state.bodies[name] = body }
        let match = state.answers.first { url.path().contains($0.key) }
        return match?.value
      }
      guard let (status, json) = answer,
        let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: nil, headerFields: nil)
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(json.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
      stream.open()
      defer { stream.close() }
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
        data.append(contentsOf: buffer[0..<count])
      }
      return data
    }
  }

  private let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Server.self]
    return URLSession(configuration: configuration)
  }()

  private let mustEncrypt = MustEncryptRooms(
    file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))

  private var make: HomeserverChannelHost.MakeRequest {
    ClientServerRequest.maker(homeserver: "https://example.org", accessToken: "token")
  }

  private var host: HomeserverChannelHost {
    HomeserverChannelHost(
      make: make, session: session, userId: "@ann:example.org", mustEncrypt: mustEncrypt)
  }

  private func serve(_ answers: [String: (Int, String)]) {
    Server.state.withLock { $0 = Server.State(answers: answers) }
  }

  private let versions = (
    200, #"{"capabilities":{"m.room_versions":{"default":"10"}}}"#
  )

  private func create() async -> SpacesError? {
    do {
      _ = try await SpaceChannelCreator().create(named: "Design", in: "!space", host: host)
      return nil
    } catch {
      return error
    }
  }

  private func body(_ name: String) throws -> [String: Any] {
    let data = try #require(Server.state.withLock { $0.bodies[name] })
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  @Test func createsTheRoomRestrictedToTheSpaceAndListsIt() async throws {
    serve([
      "capabilities": versions, "createRoom": (200, #"{"room_id":"!new"}"#),
      "m.space.child": (200, "{}"),
    ])
    #expect(await create() == nil)
    let state = try #require(try body("POST createRoom")["initial_state"] as? [[String: Any]])
    #expect(state.contains { $0["type"] as? String == "m.space.parent" })
    #expect(state.contains { $0["type"] as? String == "m.room.join_rules" })
    #expect(mustEncrypt.contains("!new"))
    #expect(
      Server.state.withLock { $0.paths }.last
        == "/_matrix/client/v3/rooms/%21space/state/m.space.child/%21new")
  }

  @Test(arguments: [
    (#"{"joined_rooms":["!new"]}"#, false), (#"{"joined_rooms":["!other"]}"#, true),
    (#"{}"#, false),
  ])
  func aPendingRoomIsGoneOnlyWhenTheServerSaysSo(json: String, isGone: Bool) async {
    serve(["joined_rooms": (200, json)])
    #expect(await host.hasLeft("!new") == isGone)
  }

  @Test func noAnswerKeepsThePendingRoom() async {
    serve([:])
    #expect(await host.hasLeft("!new") == false)
    serve(["joined_rooms": (500, "{}")])
    #expect(await host.hasLeft("!new") == false)
  }

  @Test func aRoomLeftButNotForgottenCountsAsRemoved() async {
    serve([
      "capabilities": versions, "createRoom": (200, #"{"room_id":"!new"}"#),
      "m.space.child": (403, #"{"errcode":"M_FORBIDDEN"}"#), "/leave": (200, "{}"),
      "/forget": (500, "{}"),
    ])
    #expect(await create() == .refused)
  }

  private let parents = [
    RoomAccessState.Parent(id: "!space", name: "Team", isPublic: true),
    RoomAccessState.Parent(id: "!a", name: "Other", isPublic: false),
  ]

  @Test func offersOnlyTheSpacesThatCannotJoinYet() async {
    serve([
      "m.room.join_rules": (
        200, #"{"join_rule":"restricted","allow":[{"type":"m.room_membership","room_id":"!a"}]}"#
      ),
      "m.room.history_visibility": (200, #"{"history_visibility":"joined"}"#),
    ])
    let found = await access.access(roomId: "!room", parents: parents, isEncrypted: true)
    #expect(found.isOpenToSpaces)
    #expect(
      found.offers == [
        SpaceAccessOffer(
          spaceId: "!space", spaceName: "Team", isSpacePublic: true, isEncrypted: true,
          sharesEarlierMessages: false)
      ])
  }

  @Test func unreadableRulesOfferNothing() async {
    serve(["m.room.join_rules": (403, #"{"errcode":"M_FORBIDDEN"}"#)])
    let found = await access.access(roomId: "!room", parents: parents, isEncrypted: false)
    #expect(found == RoomSpaceAccess())
  }

  @Test func aForbiddenChildLeavesAndForgetsTheRoom() async {
    serve([
      "capabilities": versions, "createRoom": (200, #"{"room_id":"!new"}"#),
      "m.space.child": (403, #"{"errcode":"M_FORBIDDEN"}"#), "/leave": (200, "{}"),
      "/forget": (200, "{}"),
    ])
    #expect(await create() == .refused)
    #expect(Server.state.withLock { $0.asked }.suffix(2) == ["POST leave", "POST forget"])
    #expect(!mustEncrypt.contains("!new"))
  }

  @Test func aLostLinkKeepsTheRoom() async {
    serve(["capabilities": versions, "createRoom": (200, #"{"room_id":"!new"}"#)])
    #expect(await create() == .notListed)
    #expect(!Server.state.withLock { $0.asked }.contains("POST leave"))
  }

  @Test func noAnswerToTheCreationIsSaidToBeUnconfirmed() async {
    serve(["capabilities": versions])
    #expect(await create() == .unconfirmed)
  }

  private var access: RoomAccessState { RoomAccessState(make: make, session: session) }

  @Test func allowingASpaceKeepsTheOtherRules() async throws {
    serve([
      "m.room.join_rules": (
        200,
        #"{"join_rule":"knock_restricted","allow":[{"type":"m.room_membership","room_id":"!a"}]}"#
      ),
      "m.room.create": (200, #"{"room_version":"10"}"#),
    ])
    try await access.allow(spaceId: "!space", roomId: "!room")
    let sent = Server.state.withLock { $0.bodies }.first { $0.key.hasPrefix("PUT") }
    let data = try #require(sent?.value)
    let content = try #require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(content["join_rule"] as? String == "knock_restricted")
    let allow = try #require(content["allow"] as? [[String: String]])
    #expect(allow.compactMap { $0["room_id"] } == ["!a", "!space"])
  }

  @Test func anOldRoomIsLeftAsItIs() async {
    serve([
      "m.room.join_rules": (200, #"{"join_rule":"invite"}"#),
      "m.room.create": (200, #"{"room_version":"6"}"#),
    ])
    await #expect(throws: RoomDetailsError.unsupportedRoomVersion) {
      try await access.allow(spaceId: "!space", roomId: "!room")
    }
    #expect(!Server.state.withLock { $0.asked }.contains { $0.hasPrefix("PUT") })
  }

  @Test func rulesThatCannotBeReadAreNotOverwritten() async {
    serve(["m.room.join_rules": (500, "{}")])
    await #expect(throws: RoomDetailsError.requestFailed) {
      try await access.allow(spaceId: "!space", roomId: "!room")
    }
    #expect(!Server.state.withLock { $0.asked }.contains { $0.hasPrefix("PUT") })
  }
}
