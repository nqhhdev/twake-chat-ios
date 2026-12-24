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

  struct Parent: Sendable {
    let id: String
    let name: String
    let isPublic: Bool
  }

  func access(roomId: String, parents: [Parent], isEncrypted: Bool) async -> RoomSpaceAccess {
    guard let rules = try? await content("m.room.join_rules", roomId: roomId) else {
      return RoomSpaceAccess()
    }
    let isOpen = SpaceAccess.isOpenToSpaces(rules)
    let missing = parents.filter { SpaceAccess.joinRules(allowing: $0.id, current: rules) != nil }
    guard !missing.isEmpty,
      let history = try? await content("m.room.history_visibility", roomId: roomId)
    else { return RoomSpaceAccess(isOpenToSpaces: isOpen) }
    let visibility = history["history_visibility"] as? String ?? "shared"
    let offers = missing.map { parent in
      SpaceAccessOffer(
        spaceId: parent.id, spaceName: parent.name, isSpacePublic: parent.isPublic,
        isEncrypted: isEncrypted,
        sharesEarlierMessages: visibility == "shared" || visibility == "world_readable")
    }
    return RoomSpaceAccess(offers: offers, isOpenToSpaces: isOpen)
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
