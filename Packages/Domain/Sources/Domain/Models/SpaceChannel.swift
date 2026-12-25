import Foundation

public enum ChildLink: Sendable, Equatable {
  case listed
  case refused
  case failed
}

public protocol SpaceChannelHost: Sendable {
  var userId: String { get }
  func defaultRoomVersion() async throws(SpacesError) -> String
  func createRoom(named name: String, in spaceId: String) async throws(SpacesError) -> String
  func list(_ roomId: String, in spaceId: String) async -> ChildLink
  func hasLeft(_ roomId: String) async -> Bool
  func discard(_ roomId: String) async -> Bool
}

public actor SpaceChannelCreator {
  private struct Key: Hashable {
    let userId: String
    let spaceId: String
    let name: String
  }

  private var unlisted: [Key: String] = [:]

  public init() {}

  public func forget() {
    unlisted = [:]
  }

  public func create(named name: String, in spaceId: String, host: some SpaceChannelHost)
    async throws(SpacesError) -> String
  {
    let key = Key(
      userId: host.userId, spaceId: spaceId,
      name: name.trimmingCharacters(in: .whitespacesAndNewlines))
    var roomId: String
    if let pending = unlisted[key], !(await host.hasLeft(pending)) {
      roomId = pending
    } else {
      unlisted[key] = nil
      let version = try await host.defaultRoomVersion()
      guard RoomVersion.supportsRestricted(version) else { throw .unsupportedRoomVersion }
      roomId = try await host.createRoom(named: key.name, in: spaceId)
    }
    switch await host.list(roomId, in: spaceId) {
    case .listed:
      unlisted[key] = nil
      return roomId
    case .refused:
      unlisted[key] = nil
      throw await host.discard(roomId) ? .refused : .refusedButKept
    case .failed:
      unlisted[key] = roomId
      throw .notListed
    }
  }
}

public struct NewChannel: Sendable, Equatable {
  public let name: String
  public let spaceId: String

  public init(name: String, spaceId: String) {
    self.name = name
    self.spaceId = spaceId
  }

  public func createRoomBody(ownServer: String?) -> [String: Any] {
    [
      "name": name,
      "preset": "private_chat",
      "visibility": "private",
      "initial_state": [
        [
          "type": "m.room.encryption", "state_key": "",
          "content": ["algorithm": "m.megolm.v1.aes-sha2"],
        ],
        SpaceState.parent(spaceId, ownServer: ownServer),
        SpaceState.restrictedJoinRules(spaceId),
        [
          "type": "m.room.history_visibility", "state_key": "",
          "content": ["history_visibility": "joined"],
        ],
      ],
    ]
  }
}

enum SpaceState {
  static func parent(_ spaceId: String, ownServer: String?) -> [String: Any] {
    [
      "type": "m.space.parent", "state_key": spaceId,
      "content": ["via": NewSpace.via(spaceId, ownServer: ownServer), "canonical": true],
    ]
  }

  static func restrictedJoinRules(_ spaceId: String) -> [String: Any] {
    [
      "type": "m.room.join_rules", "state_key": "",
      "content": [
        "join_rule": "restricted", "allow": [SpaceAccess.membership(of: spaceId)],
      ],
    ]
  }
}

public enum RoomVersion {
  public static func supportsRestricted(_ version: String) -> Bool { atLeast(8, version) }

  public static func supportsKnockRestricted(_ version: String) -> Bool { atLeast(10, version) }

  private static func atLeast(_ minimum: Int, _ version: String) -> Bool {
    Int(version).map { $0 >= minimum } ?? false
  }
}

public enum SpaceAccess {
  static func membership(of spaceId: String) -> [String: Any] {
    ["type": "m.room_membership", "room_id": spaceId]
  }

  public static func joinRules(allowing spaceId: String, current: [String: Any]) -> [String: Any]? {
    let rule = current["join_rule"] as? String ?? "invite"
    let allow = current["allow"] as? [[String: Any]] ?? []
    var content = current
    switch rule {
    case "invite":
      content["join_rule"] = "restricted"
      content["allow"] = [membership(of: spaceId)]
    case "knock":
      content["join_rule"] = "knock_restricted"
      content["allow"] = [membership(of: spaceId)]
    case "restricted", "knock_restricted":
      let isAllowed = allow.contains {
        $0["type"] as? String == "m.room_membership" && $0["room_id"] as? String == spaceId
      }
      guard !isAllowed else { return nil }
      content["allow"] = allow + [membership(of: spaceId)]
    default:
      return nil
    }
    return content
  }

  public static func isOpenToSpaces(_ content: [String: Any]) -> Bool {
    ["restricted", "knock_restricted"].contains(content["join_rule"] as? String)
  }

  public static func supports(_ content: [String: Any], roomVersion: String) -> Bool {
    content["join_rule"] as? String == "knock_restricted"
      ? RoomVersion.supportsKnockRestricted(roomVersion)
      : RoomVersion.supportsRestricted(roomVersion)
  }
}

public struct SpaceAccessOffer: Sendable, Equatable, Identifiable {
  public let spaceId: String
  public let spaceName: String
  public let isSpacePublic: Bool
  public let isEncrypted: Bool
  public let sharesEarlierMessages: Bool

  public var id: String { spaceId }

  public init(
    spaceId: String, spaceName: String, isSpacePublic: Bool, isEncrypted: Bool,
    sharesEarlierMessages: Bool
  ) {
    self.spaceId = spaceId
    self.spaceName = spaceName
    self.isSpacePublic = isSpacePublic
    self.isEncrypted = isEncrypted
    self.sharesEarlierMessages = sharesEarlierMessages
  }
}

public struct RoomSpaceAccess: Sendable, Equatable {
  public let offers: [SpaceAccessOffer]
  public let isOpenToSpaces: Bool

  public init(offers: [SpaceAccessOffer] = [], isOpenToSpaces: Bool = false) {
    self.offers = offers
    self.isOpenToSpaces = isOpenToSpaces
  }
}
