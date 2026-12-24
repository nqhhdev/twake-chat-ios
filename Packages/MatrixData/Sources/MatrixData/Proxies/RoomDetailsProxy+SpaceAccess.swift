import Domain
import Foundation
import MatrixRustSDK

extension RoomDetailsProxy {
  public func spaceAccess(roomId: String) async -> RoomSpaceAccess {
    guard let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId),
      let info = try? await room.roomInfo(), !info.isDirect, !info.isSpace,
      let powerLevels = try? await room.getPowerLevels(),
      powerLevels.canOwnUserSendState(stateEvent: .roomJoinRules)
    else { return RoomSpaceAccess() }
    let spaces = (try? await client.spaceService().joinedParentsOfChild(childId: roomId)) ?? []
    let parents = spaces.map { space in
      RoomAccessState.Parent(
        id: space.roomId, name: space.displayName.isEmpty ? space.roomId : space.displayName,
        isPublic: space.joinRule == .public)
    }
    return await accessState(client)
      .access(roomId: roomId, parents: parents, isEncrypted: await room.isEncrypted())
  }

  public func letSpaceMembersJoin(spaceId: String, roomId: String)
    async throws(RoomDetailsError)
  {
    guard let client = await clientProxy()?.client else { throw .notSignedIn }
    try await accessState(client).allow(spaceId: spaceId, roomId: roomId)
  }

  private func accessState(_ client: Client) -> RoomAccessState {
    RoomAccessState(
      make: ClientServerRequest.maker(client: client), session: .shared)
  }
}
