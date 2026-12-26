import Foundation

public struct MutualRoomCandidate: Sendable, Equatable {
  public let room: RoomInCommon
  public let isDirect: Bool
  public let isSpace: Bool
  public let isJoined: Bool
  public let memberJoined: Bool

  public init(
    room: RoomInCommon, isDirect: Bool, isSpace: Bool, isJoined: Bool, memberJoined: Bool
  ) {
    self.room = room
    self.isDirect = isDirect
    self.isSpace = isSpace
    self.isJoined = isJoined
    self.memberJoined = memberJoined
  }
}

public enum MutualRoomScan {
  public static func common(_ rooms: [MutualRoomCandidate]) -> [RoomInCommon] {
    rooms.compactMap { candidate in
      guard candidate.isJoined, !candidate.isDirect, !candidate.isSpace, candidate.memberJoined
      else { return nil }
      return candidate.room
    }
    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }
}

public enum MutualRoomsEndpoint: Sendable, Equatable {
  case stable
  case unstable

  public static let stableFeature = "uk.half-shot.msc2666.query_mutual_rooms.stable"
  public static let unstableFeature = "uk.half-shot.msc2666.query_mutual_rooms"

  public static func advertised(in unstableFeatures: Set<String>) -> MutualRoomsEndpoint? {
    if unstableFeatures.contains(stableFeature) { return .stable }
    if unstableFeatures.contains(unstableFeature) { return .unstable }
    return nil
  }

  public var version: String {
    switch self {
    case .stable: "v1"
    case .unstable: "unstable"
    }
  }

  public var path: String {
    switch self {
    case .stable: "mutual_rooms"
    case .unstable: "uk.half-shot.msc2666/user/mutual_rooms"
    }
  }
}

public enum MutualRoomsResponse {
  public static func roomIds(in body: Data) -> [String]? {
    guard let object = object(body) else { return nil }
    return object["joined"] as? [String]
  }

  public static func nextBatch(in body: Data) -> String? {
    object(body)?["next_batch"] as? String
  }

  private static func object(_ body: Data) -> [String: Any]? {
    guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      object["errcode"] == nil
    else { return nil }
    return object
  }
}

public actor MutualRoomsLookup {
  public static let freshness: Duration = .seconds(5 * 60)
  public static let scanWidth = 8

  private struct Entry: Sendable {
    let rooms: [RoomInCommon]
    let at: ContinuousClock.Instant
    let joined: [String]
  }

  private var cache: [String: Entry] = [:]

  public init() {}

  public func trimMemory() {
    cache = [:]
  }

  public func rooms(
    with userId: String, joined: [String], now: ContinuousClock.Instant = .now, supported: Bool,
    request: @Sendable () async -> [RoomInCommon]?,
    scan: @Sendable () async -> [RoomInCommon]
  ) async -> [RoomInCommon] {
    let signature = joined.sorted()
    if let entry = cache[userId], entry.joined == signature, now >= entry.at,
      now - entry.at < Self.freshness
    {
      return entry.rooms
    }
    let found: [RoomInCommon]
    if supported, let fetched = await request() {
      found = fetched
    } else {
      found = await scan()
    }
    cache[userId] = Entry(rooms: found, at: now, joined: signature)
    return found
  }
}
