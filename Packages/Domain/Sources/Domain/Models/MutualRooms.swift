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

public enum MutualRoomsResponse {
  public static func roomIds(in body: Data) -> [String]? {
    guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
      return nil
    }
    if object["errcode"] != nil { return nil }
    return object["joined"] as? [String]
  }
}

public actor MutualRoomsLookup {
  public static let feature = "uk.half-shot.msc2666"
  public static let freshness: Duration = .seconds(5 * 60)
  public static let scanWidth = 8

  private struct Entry: Sendable {
    let rooms: [RoomInCommon]
    let at: ContinuousClock.Instant
    let joined: [String]
  }

  private var cache: [String: Entry] = [:]

  public init() {}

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
