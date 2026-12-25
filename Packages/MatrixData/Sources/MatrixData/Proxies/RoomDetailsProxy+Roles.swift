import Domain
import Foundation
import MatrixRustSDK

extension RoomDetailsProxy {
  private static let powerLevelsType = "m.room.power_levels"

  public func roles(roomId: String) async throws(RoomRolesError) -> RoomRoles {
    try await readRoles(roomId: roomId).roles
  }

  public func applyRoles(_ changes: [RoomRolesChange], roomId: String)
    async throws(RoomRolesError) -> RoomRolesSaveResult
  {
    let current = try await readRoles(roomId: roomId)
    let (pending, conflicts) = current.roles.rebase(changes)
    guard conflicts.isEmpty else { return .changedMeanwhile(current.roles, conflicts) }
    guard !pending.isEmpty else { return .saved(current.roles) }
    if let problem = current.roles.problem(with: pending) { throw .rejected(problem) }
    let patched = RoomRoles.patching(
      current.content, with: pending, usersDefault: current.roles.usersDefault)
    guard let data = try? JSONSerialization.data(withJSONObject: patched),
      let json = String(data: data, encoding: .utf8)
    else { throw .failed }
    do {
      _ = try await current.room.sendStateEventRaw(
        eventType: Self.powerLevelsType, stateKey: "", content: json)
    } catch ClientError.MatrixApi(let kind, _, _, _) where kind == .forbidden {
      throw .refused
    } catch {
      DebugLog.failure("sendStateEventRaw", error)
      throw .failed
    }
    return .saved(current.roles.applying(pending))
  }

  private func readRoles(roomId: String) async throws(RoomRolesError)
    -> (room: Room, content: [String: Any], roles: RoomRoles)
  {
    guard let client = await clientProxy(), let room = try? await room(roomId),
      let info = try? await room.roomInfo()
    else { throw .unreadable }
    let isEncrypted = await room.isEncrypted()
    let content = try await serverObject(
      Self.statePath(Self.powerLevelsType, roomId: roomId), client: client)
    let creation = try await serverObject(
      Self.statePath("m.room.create", roomId: roomId), client: client)
    let members = try await serverObject(
      "rooms/\(ClientServerRequest.encode(roomId))/joined_members", client: client)
    guard let joined = members["joined"] as? [String: Any] else { throw .unreadable }
    let context = RoomRoles.Context(
      ownUserId: room.ownUserId(), joined: Set(joined.keys),
      creators: info.privilegedCreatorsRole ? Set(info.creators ?? []) : [],
      isEncrypted: isEncrypted,
      isBroadcastChannel: creation["type"] as? String == RoomRoles.broadcastRoomType)
    guard let roles = RoomRoles(content: content, context: context) else { throw .unreadable }
    return (room, content, roles)
  }

  private func serverObject(_ path: String, client: ClientProxy) async throws(RoomRolesError)
    -> [String: Any]
  {
    guard let request = ClientServerRequest.make(client: client.client, path: path),
      let object = await ClientServerRequest.object(request)
    else { throw .unreadable }
    return object
  }
}
