import Foundation

public struct ScrollPlace: Equatable, Sendable {
  public let roomId: String
  public let eventId: String?
  public let offset: Double

  public init(roomId: String, eventId: String?, offset: Double = 0) {
    self.roomId = roomId
    self.eventId = eventId
    self.offset = eventId == nil || !offset.isFinite ? 0 : offset
  }
}

public struct ScrollPlaceStore: Sendable {
  public static let limit = 200
  private let suiteName: String

  public init?(suiteName: String) {
    guard SharedDefaults.open(suiteName) != nil else { return nil }
    self.suiteName = suiteName
  }

  public static func inAppGroup() -> ScrollPlaceStore? {
    ScrollPlaceStore(suiteName: AppGroupContainer.defaultGroupIdentifier)
  }

  private var defaults: UserDefaults? { SharedDefaults.open(suiteName) }

  private static let keyPrefix = "scroll."

  static func key(_ slot: AccountSlot) -> String { keyPrefix + slot.id }

  private static let openKeyPrefix = "openPlace."

  private static func openKey(_ slot: AccountSlot) -> String { openKeyPrefix + slot.id }

  public func takeOpenPlace(for slot: AccountSlot) -> String? {
    let place = defaults?.string(forKey: Self.openKey(slot))
    defaults?.removeObject(forKey: Self.openKey(slot))
    return place
  }

  public func saveOpenPlace(_ place: String, for slot: AccountSlot) {
    defaults?.set(place, forKey: Self.openKey(slot))
  }

  public func places(for slot: AccountSlot) -> [ScrollPlace] {
    let stored = defaults?.object(forKey: Self.key(slot)) as? [[String]] ?? []
    return stored.compactMap { entry in
      guard let roomId = entry.first, entry.count <= 3 else { return nil }
      return ScrollPlace(
        roomId: roomId, eventId: entry.count >= 2 ? entry[1] : nil,
        offset: entry.count == 3 ? Double(entry[2]) ?? 0 : 0)
    }
  }

  public func record(_ place: ScrollPlace, for slot: AccountSlot) {
    var places = places(for: slot)
    guard places.last != place else { return }
    places.removeAll { $0.roomId == place.roomId }
    places.append(place)
    let stored = places.suffix(Self.limit).map { place in
      let offset = place.offset == 0 ? nil : String(place.offset)
      return [place.roomId] + [place.eventId, offset].compactMap { $0 }
    }
    defaults?.set(stored, forKey: Self.key(slot))
  }

  public func forget(_ slot: AccountSlot) {
    defaults?.removeObject(forKey: Self.key(slot))
    defaults?.removeObject(forKey: Self.openKey(slot))
  }

  public func forgetAll() {
    guard let defaults else { return }
    for key in defaults.dictionaryRepresentation().keys
    where key.hasPrefix(Self.keyPrefix) || key.hasPrefix(Self.openKeyPrefix) {
      defaults.removeObject(forKey: key)
    }
  }
}
