import Foundation
import Testing

@testable import AppShared

struct ScrollPlaceStoreTests {
  private let suiteName = "scroll-places-\(UUID().uuidString)"
  private let slot = AccountSlot(id: "a")

  private func makeStore() throws -> ScrollPlaceStore {
    try #require(ScrollPlaceStore(suiteName: suiteName))
  }

  @Test func aPlaceAndTheBottomComeBack() throws {
    let store = try makeStore()
    store.record(ScrollPlace(roomId: "!a", eventId: "$1"), for: slot)
    store.record(ScrollPlace(roomId: "!b", eventId: nil), for: slot)
    #expect(
      try makeStore().places(for: slot) == [
        ScrollPlace(roomId: "!a", eventId: "$1"), ScrollPlace(roomId: "!b", eventId: nil),
      ])
    store.forget(slot)
  }

  @Test func theDistanceComesBackAndAPlaceStoredWithoutOneStillReads() throws {
    let store = try makeStore()
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.set([["!old", "$1"], ["!bottom"]], forKey: ScrollPlaceStore.key(slot))
    store.record(ScrollPlace(roomId: "!new", eventId: "$2", offset: 42), for: slot)
    #expect(
      try makeStore().places(for: slot) == [
        ScrollPlace(roomId: "!old", eventId: "$1"), ScrollPlace(roomId: "!bottom", eventId: nil),
        ScrollPlace(roomId: "!new", eventId: "$2", offset: 42),
      ])
    store.forget(slot)
  }

  @Test(arguments: ["nan", "inf", "-inf", "far"])
  func aStoredDistanceThatIsNotAFiniteNumberReadsAsZero(stored: String) throws {
    let store = try makeStore()
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.set([["!a", "$1", stored]], forKey: ScrollPlaceStore.key(slot))
    #expect(store.places(for: slot) == [ScrollPlace(roomId: "!a", eventId: "$1")])
    #expect(store.places(for: slot).first?.offset == 0)
    store.forget(slot)
  }

  @Test func theOldestRoomIsDroppedPastTheLimit() throws {
    let store = try makeStore()
    for number in 0..<ScrollPlaceStore.limit {
      store.record(ScrollPlace(roomId: "!\(number)", eventId: nil), for: slot)
    }
    store.record(ScrollPlace(roomId: "!0", eventId: "$again"), for: slot)
    store.record(ScrollPlace(roomId: "!new", eventId: nil), for: slot)
    let rooms = store.places(for: slot).map(\.roomId)
    #expect(rooms.count == ScrollPlaceStore.limit)
    #expect(!rooms.contains("!1"))
    #expect(rooms.suffix(2) == ["!0", "!new"])
    store.forget(slot)
  }

  @Test func accountsAreSeparateAndForgettingOneKeepsTheOther() throws {
    let store = try makeStore()
    let other = AccountSlot(id: "b")
    store.record(ScrollPlace(roomId: "!a", eventId: "$1"), for: slot)
    store.record(ScrollPlace(roomId: "!a", eventId: "$2"), for: other)
    store.forget(slot)
    #expect(store.places(for: slot).isEmpty)
    #expect(store.places(for: other) == [ScrollPlace(roomId: "!a", eventId: "$2")])
    store.forget(other)
  }

  @Test func forgettingAllDropsEveryAccountAndNothingElse() throws {
    let store = try makeStore()
    let other = AccountSlot(id: "b")
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.set("kept", forKey: "other")
    store.record(ScrollPlace(roomId: "!a", eventId: "$1"), for: slot)
    store.record(ScrollPlace(roomId: "!b", eventId: nil), for: other)
    store.forgetAll()
    #expect(store.places(for: slot).isEmpty)
    #expect(store.places(for: other).isEmpty)
    #expect(defaults.string(forKey: "other") == "kept")
    defaults.removeObject(forKey: "other")
  }

  @Test func theOpenPlaceIsReadOnce() throws {
    let store = try makeStore()
    store.saveOpenPlace("first", for: slot)
    store.saveOpenPlace("last", for: slot)
    #expect(try makeStore().takeOpenPlace(for: slot) == "last")
    #expect(store.takeOpenPlace(for: slot) == nil)
  }

  @Test func forgettingAnAccountOrAllDropsTheOpenPlace() throws {
    let store = try makeStore()
    let other = AccountSlot(id: "b")
    store.saveOpenPlace("a", for: slot)
    store.saveOpenPlace("b", for: other)
    store.forget(slot)
    #expect(store.takeOpenPlace(for: slot) == nil)
    store.forgetAll()
    #expect(store.takeOpenPlace(for: other) == nil)
  }

  @Test func unreadableDataIsEmpty() throws {
    let store = try makeStore()
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defaults.set("not places", forKey: ScrollPlaceStore.key(slot))
    #expect(store.places(for: slot).isEmpty)
    store.record(ScrollPlace(roomId: "!a", eventId: nil), for: slot)
    #expect(store.places(for: slot) == [ScrollPlace(roomId: "!a", eventId: nil)])
    store.forget(slot)
  }
}
