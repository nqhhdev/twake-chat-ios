import AppIntents
import AppShared
import CoreSpotlight
import Domain
import Foundation
import UniformTypeIdentifiers

@MainActor
final class ChatIndex {
  nonisolated let writer: RoomIndexWriter
  private let registry: AccountRegistry
  private let background: any BackgroundAssertions
  private let pictures = WidgetAvatars(remembersFailures: true)
  private var last: Task<Void, Never>?

  init(
    writer: RoomIndexWriter, registry: AccountRegistry, background: any BackgroundAssertions
  ) {
    self.writer = writer
    self.registry = registry
    self.background = background
  }

  static func inAppGroup(registry: AccountRegistry) -> ChatIndex? {
    guard let store = RoomIndexStore.inAppGroup() else { return nil }
    let lock = SharedAppLock.inAppGroup()
    let environment = RoomIndexEnvironment(
      accounts: { registry.isUnreadable ? nil : registry.load() ?? AccountList() },
      appLockIsOn: { lock.isEnabled },
      changed: { TwakeShortcuts.updateAppShortcutParameters() })
    return ChatIndex(
      writer: RoomIndexWriter(
        store: store, index: SpotlightRoomIndex(), environment: environment,
        clock: ContinuousClock()),
      registry: registry, background: SystemBackgroundAssertions())
  }

  func roomsChanged(
    _ rooms: [RoomSummary], favourites: [RoomSummary], isComplete: Bool, slot: AccountSlot,
    media: any MediaRepository, isGone: @escaping @Sendable (String) async -> Bool
  ) {
    let pictures = pictures
    enqueue { writer in
      await writer.update(slot) { known in
        await IndexedRooms.update(
          rooms + favourites, known: known, isComplete: isComplete, isGone: isGone
        ) {
          await pictures.thumbnail($0, media: media)
        }
      }
    }
  }

  func roomGone(_ roomId: String, slot: AccountSlot) {
    enqueue { await $0.removeRoom(roomId, in: slot) }
  }

  func remove(_ slot: AccountSlot) async {
    await pictures.removeAll()
    enqueue { await $0.remove(slot) }
    await last?.value
  }

  func privacyChanged() {
    enqueue { await $0.privacyChanged() }
  }

  func refresh() {
    enqueue { await $0.refresh() }
  }

  func enteredBackground() {
    let finished = background.begin("Chat index")
    let previous = last
    let writer = writer
    Task {
      await previous?.value
      await writer.flush()
      finished()
    }
  }

  private func enqueue(_ work: @escaping @Sendable (RoomIndexWriter) async -> Void) {
    let previous = last
    let writer = writer
    last = Task {
      await previous?.value
      await work(writer)
    }
  }
}

enum IndexedRooms {
  static func update(
    _ rooms: [RoomSummary], known: [String: RoomIndexSnapshot.Room], isComplete: Bool,
    isGone: @escaping @Sendable (String) async -> Bool,
    picture: @escaping @Sendable (MediaReference) async -> Data?
  ) async -> RoomIndexUpdate {
    var joined: [RoomSummary] = []
    var excluded: Set<String> = []
    for room in rooms {
      if room.isInvite || room.isSpace || room.isArchived {
        excluded.insert(room.id)
      } else if joined.count < RoomIndexSnapshot.maximumRooms {
        joined.append(room)
      }
    }
    let wanted = joined.prefix(RoomIndexSnapshot.maximumPictures).compactMap { room in
      room.avatar.flatMap { avatar in
        known[room.id]?.pictureSource == avatar.source ? nil : (id: room.id, avatar: avatar)
      }
    }
    let fetched = await wanted.concurrentMap(atMost: 4) { item in
      (item.id, await picture(item.avatar))
    }
    let found = Dictionary(fetched, uniquingKeysWith: { first, _ in first })
    return RoomIndexUpdate(
      rooms: joined.map { room in
        let kept = known[room.id]
        let isSame = kept?.pictureSource == room.avatar?.source
        return RoomIndexSnapshot.Room(
          id: room.id, name: room.name,
          picture: isSame ? kept?.picture : found[room.id] ?? nil,
          pictureSource: room.avatar?.source)
      },
      excluded: excluded, isComplete: isComplete, isGone: isGone)
  }
}

struct SpotlightRoomIndex: RoomSearchIndex {
  static let name = "chats"
  private static let batch = 500

  private var index: CSSearchableIndex {
    CSSearchableIndex(
      name: Self.name, protectionClass: .completeUntilFirstUserAuthentication)
  }

  func index(_ rooms: [IndexedRoom]) async throws {
    for start in stride(from: 0, to: rooms.count, by: Self.batch) {
      let items = rooms[start..<min(start + Self.batch, rooms.count)].map(Self.item)
      try await index.indexSearchableItems(items)
    }
  }

  func remove(identifiers: [String]) async throws {
    try await index.deleteSearchableItems(withIdentifiers: identifiers)
  }

  func remove(domains: [String]) async throws {
    try await index.deleteSearchableItems(withDomainIdentifiers: domains)
  }

  func removeAll() async throws {
    try await index.deleteAllSearchableItems()
  }

  static func item(_ room: IndexedRoom) -> CSSearchableItem {
    let attributes = CSSearchableItemAttributeSet(contentType: .item)
    attributes.title = room.name
    attributes.displayName = room.name
    attributes.thumbnailData = room.picture
    let item = CSSearchableItem(
      uniqueIdentifier: room.identifier, domainIdentifier: room.domain, attributeSet: attributes)
    item.expirationDate = .distantFuture
    return item
  }

  static func link(_ activity: NSUserActivity) -> WidgetLink? {
    (activity.userInfo?[CSSearchableItemActivityIdentifier] as? String)
      .flatMap(URL.init(string:))
      .flatMap(WidgetLink.init(url:))
  }
}
