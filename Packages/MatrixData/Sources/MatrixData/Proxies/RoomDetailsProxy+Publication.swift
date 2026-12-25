import Domain
import Foundation
import MatrixRustSDK

extension RoomDetailsProxy {
  public func publication(roomId: String) async throws(RoomDetailsError) -> RoomPublication? {
    guard let capabilities,
      await capabilities.current().twakeChat.publicGroups.isEnabled
    else { return nil }
    let room = try await room(roomId)
    guard let client = await clientProxy(), let info = try? await room.roomInfo(),
      let powerLevels = try? await room.getPowerLevels(),
      let serverName = ServerCapabilitiesParser.serverName(ofUserId: room.ownUserId())
    else { throw .requestFailed }
    guard !info.isDirect, !info.isSpace,
      powerLevels.canOwnUserSendState(stateEvent: .roomCanonicalAlias)
    else { return nil }
    let host = SDKRoomAddressHost(client: client, room: room, roomId: roomId)
    let addresses = try? await host.addresses()
    return RoomPublication(
      listing: Self.listing(try? await room.getRoomVisibility()),
      address: addresses.map(\.canonical) ?? info.canonicalAlias, serverName: serverName)
  }

  public func setListed(_ listed: Bool, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    do {
      if listed {
        guard Self.allowsListing(try await room.latestEncryptionState()) else {
          throw RoomDetailsError.requestFailed
        }
      }
      try await room.updateRoomVisibility(visibility: listed ? .public : .private)
    } catch {
      throw .requestFailed
    }
  }

  public func setAddress(_ localPart: String?, roomId: String) async throws(RoomDetailsError) {
    let room = try await room(roomId)
    guard let client = await clientProxy(),
      let serverName = ServerCapabilitiesParser.serverName(ofUserId: room.ownUserId())
    else { throw .requestFailed }
    let change = RoomAddressChange(
      host: SDKRoomAddressHost(client: client, room: room, roomId: roomId), roomId: roomId,
      serverName: serverName)
    guard let localPart else { return try await change.remove() }
    guard RoomAddress.isValid(localPart: localPart, serverName: serverName) else {
      throw .requestFailed
    }
    try await change.set(RoomAddress.alias(localPart: localPart, serverName: serverName))
  }

  static func allowsListing(_ state: EncryptionState) -> Bool {
    state == .notEncrypted
  }

  static func listing(_ visibility: RoomVisibility?) -> RoomPublication.Listing {
    switch visibility {
    case .public: .listed
    case .private: .unlisted
    case .custom, nil: .unknown
    }
  }
}

private struct SDKRoomAddressHost: RoomAddressHost {
  let client: ClientProxy
  let room: Room
  let roomId: String

  func addresses() async throws -> RoomAddresses {
    guard
      let request = ClientServerRequest.make(
        client: client.client,
        path: RoomDetailsProxy.statePath("m.room.canonical_alias", roomId: roomId)),
      let (status, data) = await ClientServerRequest.answer(request)
    else { throw RoomDetailsError.requestFailed }
    if status == 404 { return RoomAddresses() }
    guard status == 200,
      let content = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw RoomDetailsError.requestFailed }
    let canonical = content["alias"] as? String
    return RoomAddresses(
      canonical: canonical.flatMap { $0.isEmpty ? nil : $0 },
      alternatives: content["alt_aliases"] as? [String] ?? [])
  }

  func owner(of alias: String) async throws -> String? {
    try await client.client.resolveRoomAlias(roomAlias: alias)?.roomId
  }

  func publish(_ alias: String) async throws -> Bool {
    try await room.publishRoomAliasInRoomDirectory(alias: alias)
  }

  func unpublish(_ alias: String) async throws -> Bool {
    try await room.removeRoomAliasFromRoomDirectory(alias: alias)
  }

  func setCanonical(_ alias: String?, alternatives: [String]) async throws {
    try await room.updateCanonicalAlias(alias: alias, altAliases: alternatives)
  }
}
