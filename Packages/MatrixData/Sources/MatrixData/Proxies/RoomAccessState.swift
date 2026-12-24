import Domain
import Foundation

struct RoomAccessState: Sendable {
  let make: HomeserverChannelHost.MakeRequest
  let session: URLSession

  func content(_ type: String, roomId: String) async throws(RoomDetailsError) -> [String: Any] {
    guard let (status, object) = await answer(type, roomId: roomId) else { throw .requestFailed }
    if status == 404, object["errcode"] as? String == "M_NOT_FOUND" { return [:] }
    guard status == 200 else { throw .requestFailed }
    return object
  }

  func allow(spaceId: String, roomId: String) async throws(RoomDetailsError) {
    let current = try await content("m.room.join_rules", roomId: roomId)
    guard let changed = SpaceAccess.joinRules(allowing: spaceId, current: current) else { return }
    let create = try await content("m.room.create", roomId: roomId)
    let version = create["room_version"] as? String ?? "1"
    guard SpaceAccess.supports(changed, roomVersion: version) else {
      throw .unsupportedRoomVersion
    }
    let body = try? JSONSerialization.data(withJSONObject: changed)
    guard let body, await answer("m.room.join_rules", roomId: roomId, body: body)?.0 == 200 else {
      throw .requestFailed
    }
  }

  private func answer(_ type: String, roomId: String, body: Data? = nil) async
    -> (Int, [String: Any])?
  {
    let path = RoomDetailsProxy.statePath(type, roomId: roomId)
    guard let request = make(path, body == nil ? "GET" : "PUT", body),
      let (data, response) = try? await session.data(for: request),
      let http = response as? HTTPURLResponse
    else { return nil }
    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return (http.statusCode, object ?? [:])
  }
}
