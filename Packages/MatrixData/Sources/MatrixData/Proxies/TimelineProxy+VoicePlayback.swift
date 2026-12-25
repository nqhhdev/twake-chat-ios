import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  public func canStillPlay(eventId: String, senderId: String) async -> VoicePlayability {
    guard let client = await clientProxy()?.client, let session = try? client.session(),
      let homeserver = URL(string: session.homeserverUrl)
    else { return .unreadable }
    let check = VoicePlayCheck(
      homeserver: homeserver, accessToken: session.accessToken, userId: session.userId)
    return await check.answer(roomId: roomId, eventId: eventId, senderId: senderId)
  }
}

struct VoicePlayCheck {
  typealias Transport = @Sendable (URLRequest) async -> (Int, Data)?

  static let session = URLSession(configuration: .ephemeral)
  private static let timeout: TimeInterval = 15

  let homeserver: URL
  let accessToken: String
  let userId: String
  var send: Transport = { await VoicePlayCheck.overNetwork($0) }

  func answer(roomId: String, eventId: String, senderId: String) async -> VoicePlayability {
    let me = ClientServerRequest.encode(userId)
    let room = "rooms/\(ClientServerRequest.encode(roomId))"
    guard let ignored = await get("user/\(me)/account_data/m.ignored_user_list") else {
      return .unreadable
    }
    switch ignored.status {
    case 200:
      guard let users = ignored.object?["ignored_users"] as? [String: Any] else {
        return .unreadable
      }
      if users[senderId] != nil { return .gone }
    case 404: break
    default: return .unreadable
    }
    guard let member = await get("\(room)/state/m.room.member/\(me)"), member.status == 200,
      member.object?["membership"] as? String == "join",
      let event = await get("\(room)/event/\(ClientServerRequest.encode(eventId))")
    else { return .unreadable }
    if event.status == 404 { return .gone }
    guard event.status == 200, let object = event.object else { return .unreadable }
    let unsigned = object["unsigned"] as? [String: Any]
    let content = object["content"] as? [String: Any]
    let type = object["type"] as? String
    guard unsigned?["redacted_because"] == nil, content?.isEmpty == false,
      type == "m.room.message" || type == "m.room.encrypted"
    else { return .gone }
    return .playable
  }

  private func get(_ path: String) async -> (status: Int, object: [String: Any]?)? {
    guard
      var request = ClientServerRequest.make(
        homeserver: homeserver, accessToken: accessToken, path: path)
    else { return nil }
    request.timeoutInterval = Self.timeout
    guard let (status, data) = await send(request) else { return nil }
    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return (status, object)
  }

  static func overNetwork(
    _ request: URLRequest, session: URLSession = VoicePlayCheck.session
  ) async -> (Int, Data)? {
    guard let (data, response) = try? await session.data(for: request),
      let http = response as? HTTPURLResponse
    else { return nil }
    return (http.statusCode, data)
  }
}
