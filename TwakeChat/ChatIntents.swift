import AppIntents
import AppShared
import Domain
import Foundation

struct RoomEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chat"
  static let defaultQuery = RoomEntityQuery()

  let id: String
  let name: String?
  let account: String?
  let picture: Data?

  var displayRepresentation: DisplayRepresentation {
    guard let name else { return DisplayRepresentation(title: "Chat") }
    return DisplayRepresentation(
      title: "\(name)", subtitle: account.map { "\($0)" },
      image: picture.map { DisplayRepresentation.Image(data: $0) })
  }
}

struct RoomEntityQuery: EntityStringQuery {
  static let suggestions = 20
  static let matches = 50

  var directory: @Sendable () -> RoomDirectory = { RoomEntityQuery.stored() }
  var accountCount: @Sendable () -> Int = {
    AccountRegistry.inAppGroup()?.load()?.accounts.count ?? 0
  }

  static func stored() -> RoomDirectory {
    RoomDirectory(
      snapshot: RoomIndexStore.inAppGroup()?.load(),
      appLockIsOn: SharedAppLock.inAppGroup().isEnabled,
      accounts: AccountRegistry.inAppGroup()?.load() ?? AccountList())
  }

  func entities(for identifiers: [String]) async throws -> [RoomEntity] {
    entities(directory().items(for: identifiers))
  }

  func entities(matching string: String) async throws -> [RoomEntity] {
    entities(
      directory().items(limit: Self.matches) { TextMatch.contains($0, query: string) })
  }

  func suggestedEntities() async throws -> [RoomEntity] {
    entities(directory().items(limit: Self.suggestions))
  }

  private func entities(_ items: [RoomDirectory.Item]) -> [RoomEntity] {
    let namesAccount = accountCount() > 1
    return items.compactMap { item in
      item.id.map {
        RoomEntity(
          id: $0, name: item.name,
          account: namesAccount && item.name != nil ? item.link.userId : nil,
          picture: item.picture)
      }
    }
  }
}

enum ChatIntentError: Error, CustomLocalizedStringResourceConvertible {
  case unavailable

  var localizedStringResource: LocalizedStringResource {
    "This chat is not on this device any more."
  }
}

enum ChatIntentRoute {
  @MainActor
  static func open(_ identifier: String, draft: String?) async throws {
    guard let link = URL(string: identifier).flatMap(WidgetLink.init(url:)),
      let accounts = AppDelegate.accounts, accounts.list.account(userId: link.userId) != nil
    else { throw ChatIntentError.unavailable }
    await accounts.open(link, draft: draft)
  }
}

struct OpenChatIntent: AppIntent {
  static let title: LocalizedStringResource = "Open Chat"
  static let openAppWhenRun = true

  @Parameter(title: "Chat")
  var room: RoomEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Open \(\.$room)")
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    try await ChatIntentRoute.open(room.id, draft: nil)
    return .result()
  }
}

struct SendChatMessageIntent: AppIntent {
  static let title: LocalizedStringResource = "Send Message"
  static let description = IntentDescription(
    "Opens the chat with your text ready to send. Nothing is sent until you send it.")
  static let openAppWhenRun = true

  @Parameter(title: "Chat")
  var room: RoomEntity

  @Parameter(title: "Message", requestValueDialog: "What is your message?")
  var text: String

  static var parameterSummary: some ParameterSummary {
    Summary("Send \(\.$text) to \(\.$room)")
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    try await ChatIntentRoute.open(room.id, draft: text)
    return .result()
  }
}

struct TwakeShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: OpenChatIntent(),
      phrases: [
        "Open \(\.$room) in \(.applicationName)",
        "Open a chat in \(.applicationName)",
      ],
      shortTitle: "Open Chat", systemImageName: "bubble.left")
    AppShortcut(
      intent: SendChatMessageIntent(),
      phrases: [
        "Send a message to \(\.$room) with \(.applicationName)",
        "Send a message with \(.applicationName)",
      ],
      shortTitle: "Send Message", systemImageName: "paperplane")
  }
}

struct AccountEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
  static let defaultQuery = AccountEntityQuery()

  let id: String
  let name: String?
  let position: Int

  var displayRepresentation: DisplayRepresentation {
    guard let name else { return DisplayRepresentation(title: "Account \(position)") }
    return DisplayRepresentation(title: "\(name)")
  }
}

struct AccountEntityQuery: EntityQuery {
  static func entities(_ accounts: AccountList, appLockIsOn: Bool?) -> [AccountEntity] {
    accounts.accounts.enumerated().map { index, account in
      AccountEntity(
        id: account.userId, name: appLockIsOn == false ? account.userId : nil, position: index + 1)
    }
  }

  private func stored() -> [AccountEntity] {
    Self.entities(
      AccountRegistry.inAppGroup()?.load() ?? AccountList(),
      appLockIsOn: SharedAppLock.inAppGroup().isEnabled)
  }

  func entities(for identifiers: [String]) async throws -> [AccountEntity] {
    stored().filter { identifiers.contains($0.id) }
  }

  func suggestedEntities() async throws -> [AccountEntity] {
    stored()
  }
}

struct AccountFocusFilter: SetFocusFilterIntent {
  static let title: LocalizedStringResource = "Choose accounts"
  static let description = IntentDescription(
    "Messages of the other accounts arrive silently while this Focus is on. Calls still ring.")

  @Parameter(title: "Accounts")
  var accounts: [AccountEntity]?

  var displayRepresentation: DisplayRepresentation {
    let chosen = accounts ?? []
    guard !chosen.isEmpty else { return DisplayRepresentation(title: "All accounts") }
    return DisplayRepresentation(title: "Accounts: \(chosen.count)")
  }

  func perform() async throws -> some IntentResult {
    FocusFilterStore.inAppGroup().record(FocusFilter(accounts: (accounts ?? []).map(\.id)))
    return .result()
  }
}
