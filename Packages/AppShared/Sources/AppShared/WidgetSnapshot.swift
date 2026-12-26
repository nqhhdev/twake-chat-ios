import Foundation

public struct WidgetSnapshot: Codable, Sendable, Equatable {
  public static let currentVersion = 1
  public static let maximumBytes = 50 * 1024
  public static let maximumRooms = 3
  public static let maximumFavourites = 8
  public static let maximumNameLength = 60
  public static let maximumPreviewLength = 120
  public static let maximumAvatarBytes = 4 * 1024
  public static let avatarPixels = 64

  public struct Room: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var unread: Int
    public var activity: Date?
    public var avatar: Data?
    public var preview: String?

    public init(
      id: String, name: String, unread: Int, activity: Date? = nil, avatar: Data? = nil,
      preview: String? = nil
    ) {
      self.id = id
      self.name = Self.clipped(name, to: WidgetSnapshot.maximumNameLength)
      self.unread = max(0, unread)
      self.activity = activity
      self.avatar = avatar.flatMap {
        $0.count <= WidgetSnapshot.maximumAvatarBytes ? $0 : nil
      }
      self.preview = preview.map { Self.clipped($0, to: WidgetSnapshot.maximumPreviewLength) }
    }

    private static func clipped(_ text: String, to length: Int) -> String {
      String(String.UnicodeScalarView(text.unicodeScalars.prefix(length)))
    }
  }

  public struct Account: Codable, Sendable, Equatable {
    public var slot: String
    public var userId: String?
    public var unreadTotal: Int
    public var rooms: [Room]
    public var favourites: [Room]

    public init(
      slot: String, userId: String?, unreadTotal: Int, rooms: [Room] = [],
      favourites: [Room] = []
    ) {
      self.slot = slot
      self.userId = userId
      self.unreadTotal = max(0, unreadTotal)
      self.rooms = Array(rooms.prefix(WidgetSnapshot.maximumRooms))
      self.favourites = Array(favourites.prefix(WidgetSnapshot.maximumFavourites))
    }

    fileprivate mutating func mapRooms(_ change: (inout Room) -> Void) {
      for index in rooms.indices { change(&rooms[index]) }
      for index in favourites.indices { change(&favourites[index]) }
    }
  }

  public var version: Int
  public var isLocked: Bool
  public var accounts: [Account]

  public init(accounts: [Account], isLocked: Bool = false) {
    version = Self.currentVersion
    self.isLocked = isLocked
    self.accounts = accounts
  }

  public func applying(appLockIsOn: Bool?, showsPreviews: Bool) -> WidgetSnapshot {
    var result = self
    if appLockIsOn != false || isLocked {
      result.isLocked = true
      result.accounts = accounts.map {
        Account(slot: $0.slot, userId: nil, unreadTotal: $0.unreadTotal)
      }
    } else if !showsPreviews {
      result.mapRooms { $0.preview = nil }
    }
    return result
  }

  private mutating func mapRooms(_ change: (inout Room) -> Void) {
    for index in accounts.indices { accounts[index].mapRooms(change) }
  }

  public func encoded() -> Data? {
    let reductions: [(inout WidgetSnapshot) -> Void] = [
      { _ in },
      { $0.mapRooms { $0.preview = nil } },
      { snapshot in
        for index in snapshot.accounts.indices {
          for room in snapshot.accounts[index].favourites.indices {
            snapshot.accounts[index].favourites[room].avatar = nil
          }
        }
      },
      { $0.mapRooms { $0.avatar = nil } },
      { snapshot in
        for index in snapshot.accounts.indices { snapshot.accounts[index].favourites = [] }
      },
      { snapshot in
        for index in snapshot.accounts.indices { snapshot.accounts[index].rooms = [] }
      },
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var reduced = self
    for reduce in reductions {
      reduce(&reduced)
      guard let data = try? encoder.encode(reduced) else { return nil }
      if data.count <= Self.maximumBytes { return data }
    }
    return nil
  }

  public static func decoded(from data: Data) -> WidgetSnapshot? {
    struct Header: Decodable { let version: Int }
    let decoder = JSONDecoder()
    guard data.count <= maximumBytes,
      let header = try? decoder.decode(Header.self, from: data),
      header.version == currentVersion
    else { return nil }
    return try? decoder.decode(WidgetSnapshot.self, from: data)
  }
}

public struct WidgetSnapshotStore: Sendable {
  static let fileName = "widget-snapshot.json"

  public let fileURL: URL
  let lock = NSLock()

  public init(containerURL: URL) {
    fileURL = AppGroupContainer.twakeChatDirectory(in: containerURL).appending(path: Self.fileName)
  }

  public static func inAppGroup(_ group: AppGroupContainer = AppGroupContainer())
    -> WidgetSnapshotStore?
  {
    group.containerURL().map(WidgetSnapshotStore.init(containerURL:))
  }

  public func data() -> Data? { try? Data(contentsOf: fileURL) }

  public func load() -> WidgetSnapshot? {
    data().flatMap(WidgetSnapshot.decoded(from:))
  }

  public func save(_ data: Data) throws {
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

  @discardableResult
  public func delete() -> Bool {
    (try? FileManager.default.removeItem(at: fileURL)) != nil
  }
}

public struct WidgetPreviewSetting: Sendable {
  static let key = "widget.showsMessagePreviews"

  private let suiteName: String

  public init(suiteName: String) {
    self.suiteName = suiteName
  }

  public static func inAppGroup() -> WidgetPreviewSetting {
    WidgetPreviewSetting(suiteName: AppGroupContainer.defaultGroupIdentifier)
  }

  private var defaults: UserDefaults? { SharedDefaults.open(suiteName) }

  public var isEnabled: Bool { defaults?.bool(forKey: Self.key) ?? false }

  public func record(_ enabled: Bool) {
    defaults?.set(enabled, forKey: Self.key)
  }
}

public struct WidgetLink: Sendable, Equatable {
  public static let scheme = "twakechat"
  static let host = "room"

  public let userId: String
  public let roomId: String

  public init(userId: String, roomId: String) {
    self.userId = userId
    self.roomId = roomId
  }

  public var url: URL? {
    var allowed = CharacterSet()
    allowed.insert(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    guard let account = userId.addingPercentEncoding(withAllowedCharacters: allowed),
      let room = roomId.addingPercentEncoding(withAllowedCharacters: allowed)
    else { return nil }
    return URL(string: "\(Self.scheme)://\(Self.host)/\(account)/\(room)")
  }

  public init?(url: URL) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == Self.scheme, components.host == Self.host
    else { return nil }
    let parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
    guard parts.count == 2, let userId = String(parts[0]).removingPercentEncoding,
      let roomId = String(parts[1]).removingPercentEncoding, userId.hasPrefix("@"),
      roomId.hasPrefix("!")
    else { return nil }
    self.init(userId: userId, roomId: roomId)
  }
}

public struct WidgetContent: Sendable, Equatable {
  public struct Item: Sendable, Equatable, Identifiable {
    public let link: WidgetLink
    public let room: WidgetSnapshot.Room
    public var id: String { "\(link.userId) \(link.roomId)" }
  }

  public let unreadTotal: Int
  public let isLocked: Bool
  public let unread: [Item]
  public let favourites: [Item]

  public static func listLengths(upTo limit: Int) -> [Int] {
    Array(stride(from: limit, through: 1, by: -1))
  }

  public init?(
    snapshot: WidgetSnapshot?, appLockIsOn: Bool?, showsPreviews: Bool,
    count: (AccountSlot) -> Int?
  ) {
    guard let snapshot else { return nil }
    let shown = snapshot.applying(appLockIsOn: appLockIsOn, showsPreviews: showsPreviews)
    isLocked = shown.isLocked
    unreadTotal = shown.accounts.reduce(0) {
      $0 + (count(AccountSlot(id: $1.slot)) ?? $1.unreadTotal)
    }
    func items(_ rooms: (WidgetSnapshot.Account) -> [WidgetSnapshot.Room]) -> [Item] {
      shown.accounts.flatMap { account in
        guard let userId = account.userId else { return [Item]() }
        return rooms(account).map {
          Item(link: WidgetLink(userId: userId, roomId: $0.id), room: $0)
        }
      }
    }
    unread = Array(
      items(\.rooms).sorted {
        ($0.room.activity ?? .distantPast) > ($1.room.activity ?? .distantPast)
      }.prefix(WidgetSnapshot.maximumRooms))
    favourites = Array(items(\.favourites).prefix(WidgetSnapshot.maximumFavourites))
  }
}
