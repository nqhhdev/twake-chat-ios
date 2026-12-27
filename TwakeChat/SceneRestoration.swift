import AppShared
import Domain
import Foundation
import Observation
import Room
import SwiftUI

struct SavedPlace: Codable, Equatable {
  var slot: String
  var tab: String
  var filter: String?
  var folderId: String?
  var roomId: String?
  var threadRootId: String?

  var encoded: String {
    (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  init(
    slot: String, tab: String, filter: String? = nil, folderId: String? = nil,
    roomId: String? = nil, threadRootId: String? = nil
  ) {
    self.slot = slot
    self.tab = tab
    self.filter = filter
    self.folderId = folderId
    self.roomId = roomId
    self.threadRootId = threadRootId
  }

  init?(encoded: String) {
    guard let place = try? JSONDecoder().decode(SavedPlace.self, from: Data(encoded.utf8)) else {
      return nil
    }
    self = place
  }
}

@MainActor @Observable
final class SceneRestoration {
  private var pending: SavedPlace?
  @ObservationIgnored private var isSpent = false
  @ObservationIgnored private(set) var isHoldingOwnPlace = false

  var isPending: Bool { pending != nil }

  static func canRestore(isLocked: Bool, phase: ScenePhase) -> Bool {
    !isLocked && phase == .active
  }

  func begin(
    _ stored: String, slot: AccountSlot, takingOwn: () -> String? = { nil }
  ) -> SavedPlace? {
    guard !isSpent else {
      pending = nil
      return nil
    }
    isSpent = true
    let own = takingOwn()
    guard let place = SavedPlace(encoded: own ?? stored), place.slot == slot.id else { return nil }
    if place.roomId != nil {
      pending = place
      isHoldingOwnPlace = own != nil
    }
    return place
  }

  func appReachedBackground() {
    isHoldingOwnPlace = false
  }

  struct Choice: Equatable {
    var tab: String
    var filter: String?
    var folderId: String?
    var roomId: String?
    var isSearching = false
  }

  func personChose(_ choice: Choice) {
    guard let pending else { return }
    let restored = Choice(tab: pending.tab, filter: pending.filter, folderId: pending.folderId)
    if choice != restored { cancel() }
  }

  func cancel() {
    isSpent = true
    pending = nil
  }

  func restore(
    isBlocked: @MainActor () -> Bool,
    summary: @MainActor (String) async -> RoomSummary?,
    open: @MainActor (RoomSummary, String?) -> Void
  ) async {
    guard let place = pending, let roomId = place.roomId else { return }
    guard !isBlocked() else { return cancel() }
    let found = await summary(roomId)
    guard !Task.isCancelled, pending == place else { return }
    pending = nil
    guard let found, !found.isInvite, !isBlocked() else { return }
    open(found, place.threadRootId)
  }
}

extension TimelineScrollMemory {
  static func stored(in store: ScrollPlaceStore?, for slot: AccountSlot) -> TimelineScrollMemory {
    let saved = (store?.places(for: slot) ?? []).map {
      place -> (String, Position) in
      let position = place.eventId.map { Position.message(eventId: $0, offset: place.offset) }
      return (place.roomId, position ?? .bottom)
    }
    return TimelineScrollMemory(
      positions: Dictionary(saved, uniquingKeysWith: { _, last in last }),
      save: { position, roomId in
        var eventId: String?
        var offset = 0.0
        if case .message(let id, let distance) = position { (eventId, offset) = (id, distance) }
        store?.record(ScrollPlace(roomId: roomId, eventId: eventId, offset: offset), for: slot)
      },
      erase: { store?.forget(slot) })
  }
}
