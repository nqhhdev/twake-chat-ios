import Domain
import Foundation

struct HomeserverChannelHost: SpaceChannelHost {
  typealias MakeRequest = @Sendable (_ path: String, _ method: String, _ body: Data?) -> URLRequest?

  let make: MakeRequest
  let session: URLSession
  let userId: String
  let mustEncrypt: MustEncryptRooms

  private var ownServer: String? {
    userId.firstIndex(of: ":").map { String(userId[userId.index(after: $0)...]) }
  }

  func defaultRoomVersion() async throws(SpacesError) -> String {
    guard let (status, object) = await answer("capabilities"), status == 200,
      let capabilities = object["capabilities"] as? [String: Any]
    else { throw .requestFailed }
    let versions = capabilities["m.room_versions"] as? [String: Any]
    return versions?["default"] as? String ?? "1"
  }

  func createRoom(named name: String, in spaceId: String) async throws(SpacesError) -> String {
    let body = NewChannel(name: name, spaceId: spaceId).createRoomBody(ownServer: ownServer)
    guard let (status, object) = await answer("createRoom", method: "POST", json: body),
      status < 500
    else { throw .unconfirmed }
    guard status == 200, let roomId = object["room_id"] as? String else { throw .requestFailed }
    do {
      try mustEncrypt.add(roomId)
    } catch {
      throw await discard(roomId) ? .requestFailed : .refusedButKept
    }
    return roomId
  }

  func list(_ roomId: String, in spaceId: String) async -> ChildLink {
    let path =
      "rooms/\(ClientServerRequest.encode(spaceId))/state/m.space.child/"
      + ClientServerRequest.encode(roomId)
    let content = NewSpace.childContent(childId: roomId, ownServer: ownServer)
    guard let (status, object) = await answer(path, method: "PUT", json: content) else {
      return .failed
    }
    if status == 200 { return .listed }
    return status == 403 && object["errcode"] as? String == "M_FORBIDDEN" ? .refused : .failed
  }

  func hasLeft(_ roomId: String) async -> Bool {
    guard let (status, object) = await answer("joined_rooms"), status == 200,
      let joined = object["joined_rooms"] as? [String]
    else { return false }
    return !joined.contains(roomId)
  }

  func discard(_ roomId: String) async -> Bool {
    let room = "rooms/\(ClientServerRequest.encode(roomId))"
    guard await answer("\(room)/leave", method: "POST", json: [:])?.0 == 200 else { return false }
    _ = await answer("\(room)/forget", method: "POST", json: [:])
    mustEncrypt.remove(roomId)
    return true
  }

  private func answer(_ path: String, method: String = "GET", json: [String: Any]? = nil) async
    -> (Int, [String: Any])?
  {
    let body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    guard let request = make(path, method, body),
      let (data, response) = try? await session.data(for: request),
      let http = response as? HTTPURLResponse
    else { return nil }
    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return (http.statusCode, object ?? [:])
  }
}
