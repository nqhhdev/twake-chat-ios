import AppShared
import ChatList
import Domain
import Foundation
import ImageIO
import MatrixData
import Observation
import UniformTypeIdentifiers
import WidgetKit

@MainActor @Observable
final class Widgets: WidgetSettings {
  private(set) var showsPreviews: Bool
  @ObservationIgnored private let setting: WidgetPreviewSetting
  @ObservationIgnored nonisolated let writer: WidgetSnapshotWriter
  @ObservationIgnored private let registry: AccountRegistry
  @ObservationIgnored private let background: any BackgroundAssertions
  @ObservationIgnored private let avatars = WidgetAvatars()
  @ObservationIgnored private var last: Task<Void, Never>?

  init(
    setting: WidgetPreviewSetting, writer: WidgetSnapshotWriter, registry: AccountRegistry,
    background: any BackgroundAssertions
  ) {
    self.setting = setting
    self.writer = writer
    self.registry = registry
    self.background = background
    showsPreviews = setting.isEnabled
  }

  static func inAppGroup(registry: AccountRegistry) -> Widgets? {
    guard let store = WidgetSnapshotStore.inAppGroup() else { return nil }
    let setting = WidgetPreviewSetting.inAppGroup()
    let lock = SharedAppLock.inAppGroup()
    let badges = AccountBadges.inAppGroup()
    let environment = WidgetEnvironment(
      accounts: { registry.isUnreadable ? nil : registry.load() ?? AccountList() },
      appLockIsOn: { lock.isEnabled },
      showsPreviews: { setting.isEnabled },
      count: { badges?.recorded(for: $0) },
      reload: { WidgetCenter.shared.reloadAllTimelines() })
    return Widgets(
      setting: setting,
      writer: WidgetSnapshotWriter(
        store: store, environment: environment, clock: ContinuousClock()),
      registry: registry, background: SystemBackgroundAssertions())
  }

  func setShowsPreviews(_ shows: Bool) {
    showsPreviews = shows
    setting.record(shows)
    privacyChanged()
  }

  nonisolated func sessionChanged(_ change: SessionChange, in slot: AccountSlot) {
    switch change {
    case .signedOut, .storeCleared: writer.scrub(slot)
    case .signedIn, .storeMissing: break
    }
  }

  func roomsChanged(
    _ rooms: [RoomSummary], favourites: [RoomSummary], slot: AccountSlot,
    media: any MediaRepository
  ) {
    let registry = registry
    let avatars = avatars
    enqueue { writer in
      await writer.update(slot) {
        guard let userId = registry.load()?.account(slot: slot)?.userId else { return nil }
        return await WidgetRooms.account(
          slot: slot, userId: userId, rooms: rooms, favourites: favourites
        ) {
          await avatars.thumbnail($0, media: media)
        }
      }
    }
  }

  func remove(_ slot: AccountSlot) async {
    writer.scrub(slot)
    await avatars.removeAll()
    enqueue { await $0.remove(slot) }
    await last?.value
  }

  func privacyChanged() {
    writer.scrub()
    enqueue { await $0.privacyChanged() }
  }

  func refresh() {
    enqueue { await $0.refresh() }
  }

  func enteredBackground() {
    let finished = background.begin("Widgets")
    let previous = last
    let writer = writer
    Task {
      await previous?.value
      await writer.flush()
      finished()
    }
  }

  private func enqueue(_ work: @escaping @Sendable (WidgetSnapshotWriter) async -> Void) {
    let previous = last
    let writer = writer
    last = Task {
      await previous?.value
      await work(writer)
    }
  }
}

enum WidgetRooms {
  static func account(
    slot: AccountSlot, userId: String, rooms: [RoomSummary], favourites others: [RoomSummary] = [],
    avatar: @escaping @Sendable (MediaReference) async -> Data?
  ) async -> WidgetSnapshot.Account {
    var seen = Set<String>()
    let joined = (rooms + others).filter {
      !$0.isInvite && !$0.isSpace && !$0.isArchived && seen.insert($0.id).inserted
    }
    let unread = Array(
      joined.filter { $0.isUnread && !$0.isMuted }
        .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
        .prefix(WidgetSnapshot.maximumRooms))
    let favourites = Array(
      joined.filter(\.isFavourite).prefix(WidgetSnapshot.maximumFavourites))
    let pictures = await pictures(
      Set((unread + favourites).compactMap(\.avatar)), from: avatar)
    var entries: [String: WidgetSnapshot.Room] = [:]
    for room in unread + favourites {
      let preview = await ChatListViewModel.preview(of: room)
      entries[room.id] = WidgetSnapshot.Room(
        id: room.id, name: room.name, unread: room.badgeCount, activity: room.lastActivity,
        avatar: room.avatar.flatMap { pictures[$0] }, preview: preview)
    }
    return WidgetSnapshot.Account(
      slot: slot.id, userId: userId, unreadTotal: RoomSummary.appBadge(for: rooms),
      rooms: unread.compactMap { entries[$0.id] },
      favourites: favourites.compactMap { entries[$0.id] })
  }

  private static func pictures(
    _ references: Set<MediaReference>,
    from avatar: @escaping @Sendable (MediaReference) async -> Data?
  ) async -> [MediaReference: Data] {
    await withTaskGroup(of: (MediaReference, Data?).self) { group in
      for reference in references {
        group.addTask { (reference, await avatar(reference)) }
      }
      var found: [MediaReference: Data] = [:]
      for await (reference, data) in group { found[reference] = data }
      return found
    }
  }

  static func tiny(_ data: Data) -> Data? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: WidgetSnapshot.avatarPixels,
    ]
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let destination = CGImageDestinationCreateWithData(
        output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image,
      [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
  }
}

actor WidgetAvatars {
  static let timeout = Duration.seconds(3)

  private let remembersFailures: Bool
  private var cache: [MediaReference: Data] = [:]
  private var failed: Set<MediaReference> = []

  init(remembersFailures: Bool = false) {
    self.remembersFailures = remembersFailures
  }

  func thumbnail(_ reference: MediaReference, media: any MediaRepository) async -> Data? {
    if let cached = cache[reference] { return cached }
    if failed.contains(reference) { return nil }
    let pixels = WidgetSnapshot.avatarPixels
    let data = try? await withTimeout(Self.timeout) {
      try await media.thumbnail(reference, width: pixels, height: pixels)
    }
    let tiny = data.flatMap(WidgetRooms.tiny)
    cache[reference] = tiny
    if tiny == nil, remembersFailures { failed.insert(reference) }
    return tiny
  }

  func removeAll() {
    failed = []
    cache = [:]
  }
}
