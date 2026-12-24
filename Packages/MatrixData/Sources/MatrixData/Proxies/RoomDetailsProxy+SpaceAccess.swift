import Domain
import Foundation
import MatrixRustSDK

extension RoomDetailsProxy {
  public func spaceAccessOffers(roomId: String) async -> [SpaceAccessOffer] {
    guard let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId),
      let info = try? await room.roomInfo(), !info.isDirect, !info.isSpace,
      let powerLevels = try? await room.getPowerLevels(),
      powerLevels.canOwnUserSendState(stateEvent: .roomJoinRules),
      let spaces = try? await client.spaceService().joinedParentsOfChild(childId: roomId),
      !spaces.isEmpty
    else { return [] }
    let state = accessState(client)
    guard let rules = try? await state.content("m.room.join_rules", roomId: roomId),
      let history = try? await state.content("m.room.history_visibility", roomId: roomId)
    else { return [] }
    let visibility = history["history_visibility"] as? String ?? "shared"
    let isEncrypted = await room.isEncrypted()
    return spaces.filter { SpaceAccess.joinRules(allowing: $0.roomId, current: rules) != nil }
      .map { space in
        SpaceAccessOffer(
          spaceId: space.roomId,
          spaceName: space.displayName.isEmpty ? space.roomId : space.displayName,
          isSpacePublic: space.joinRule == .public, isEncrypted: isEncrypted,
          sharesEarlierMessages: visibility == "shared" || visibility == "world_readable")
      }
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
