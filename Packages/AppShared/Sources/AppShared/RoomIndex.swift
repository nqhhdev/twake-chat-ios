import Foundation

public struct RoomIndexSnapshot: Codable, Sendable, Equatable {
  public static let currentVersion = 1
  public static let maximumBytes = 2 * 1024 * 1024
  public static let maximumRooms = 2000
  public static let maximumPictures = 100
  public static let maximumNameLength = 60
  public static let maximumPictureBytes = 4 * 1024

  public struct Room: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var picture: Data?
    public var pictureSource: String?

    public init(id: String, name: String, picture: Data? = nil, pictureSource: String? = nil) {
      self.id = id
      self.name = String(
        String.UnicodeScalarView(
          name.unicodeScalars.prefix(RoomIndexSnapshot.maximumNameLength)))
      self.picture = picture.flatMap {
        $0.count <= RoomIndexSnapshot.maximumPictureBytes ? $0 : nil
      }
      self.pictureSource = self.picture == nil ? nil : pictureSource
    }
  }

  public struct Account: Codable, Sendable, Equatable {
    public var slot: String
    public var userId: String
    public var rooms: [Room]

    public init(slot: String, userId: String, rooms: [Room]) {
      self.slot = slot
      self.userId = userId
      self.rooms = Array(rooms.prefix(RoomIndexSnapshot.maximumRooms))
    }
  }

  public var version: Int
  public var accounts: [Account]

  public init(accounts: [Account] = []) {
    version = Self.currentVersion
    self.accounts = accounts
  }

  func encoded(maximumBytes: Int = maximumBytes) -> (snapshot: RoomIndexSnapshot, data: Data)? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var reduced = self
    var keptPictures = Self.maximumPictures
    while true {
      guard let data = try? encoder.encode(reduced) else { return nil }
      if data.count <= maximumBytes { return (reduced, data) }
      if keptPictures >= 0 {
        for account in reduced.accounts.indices {
          for room in reduced.accounts[account].rooms.indices.dropFirst(keptPictures) {
            reduced.accounts[account].rooms[room].picture = nil
            reduced.accounts[account].rooms[room].pictureSource = nil
          }
        }
        keptPictures = keptPictures == 0 ? -1 : keptPictures / 4
      } else {
        guard reduced.accounts.contains(where: { !$0.rooms.isEmpty }) else { return nil }
        for account in reduced.accounts.indices {
          let count = reduced.accounts[account].rooms.count
          reduced.accounts[account].rooms = Array(reduced.accounts[account].rooms.prefix(count / 2))
        }
      }
    }
  }

  public static func decoded(from data: Data) -> RoomIndexSnapshot? {
    struct Header: Decodable { let version: Int }
    let decoder = JSONDecoder()
    guard data.count <= maximumBytes,
      let header = try? decoder.decode(Header.self, from: data),
      header.version == currentVersion
    else { return nil }
    return try? decoder.decode(RoomIndexSnapshot.self, from: data)
  }
}

public struct RoomIndexStore: Sendable {
  static let fileName = "room-index.json"
  static let markerName = "room-index.removal"

  public let fileURL: URL

  public init(containerURL: URL) {
    fileURL = AppGroupContainer.twakeChatDirectory(in: containerURL).appending(path: Self.fileName)
  }

  public static func inAppGroup(_ group: AppGroupContainer = AppGroupContainer())
    -> RoomIndexStore?
  {
    group.containerURL().map(RoomIndexStore.init(containerURL:))
  }

  public func load() -> RoomIndexSnapshot? {
    (try? Data(contentsOf: fileURL)).flatMap(RoomIndexSnapshot.decoded(from:))
  }

  func save(_ data: Data) throws {
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    #if os(iOS)
      try data.write(
        to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    #else
      try data.write(to: fileURL, options: [.atomic])
    #endif
    BackupExclusion.exclude(fileURL)
  }

  func delete() {
    try? FileManager.default.removeItem(at: fileURL)
  }

  private var markerURL: URL {
    fileURL.deletingLastPathComponent().appending(path: Self.markerName)
  }

  var hasRemovalMarker: Bool {
    FileManager.default.fileExists(atPath: markerURL.path(percentEncoded: false))
  }

  func markRemoval() {
    try? FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data().write(to: markerURL)
  }

  func clearRemovalMarker() {
    try? FileManager.default.removeItem(at: markerURL)
  }
}

public struct RoomDirectory: Sendable {
  public struct Item: Sendable, Equatable {
    public let link: WidgetLink
    public let name: String?
    public let picture: Data?

    public var id: String? { link.url?.absoluteString }
  }

  private let snapshot: RoomIndexSnapshot?
  private let isLocked: Bool
  private let accounts: AccountList

  public init(snapshot: RoomIndexSnapshot?, appLockIsOn: Bool?, accounts: AccountList) {
    isLocked = appLockIsOn != false
    self.snapshot = isLocked ? nil : snapshot
    self.accounts = accounts
  }

  public func items(
    limit: Int, matching matches: (String) -> Bool = { _ in true }
  ) -> [Item] {
    var found: [Item] = []
    for account in listed() {
      for room in account.rooms where found.count < limit && matches(room.name) {
        found.append(
          Item(
            link: WidgetLink(userId: account.userId, roomId: room.id), name: room.name,
            picture: room.picture))
      }
    }
    return found
  }

  public func items(for identifiers: [String]) -> [Item] {
    let links = identifiers.compactMap { URL(string: $0).flatMap(WidgetLink.init(url:)) }
      .filter { accounts.account(userId: $0.userId) != nil }
    guard !isLocked else { return links.map { Item(link: $0, name: nil, picture: nil) } }
    return links.compactMap { link in
      listed().first { $0.userId == link.userId }?.rooms.first { $0.id == link.roomId }
        .map { Item(link: link, name: $0.name, picture: $0.picture) }
    }
  }

  private func listed() -> [RoomIndexSnapshot.Account] {
    let known = (snapshot?.accounts ?? []).filter {
      accounts.account(slot: AccountSlot(id: $0.slot))?.userId == $0.userId
    }
    let active = accounts.active?.userId
    return known.filter { $0.userId == active } + known.filter { $0.userId != active }
  }
}
