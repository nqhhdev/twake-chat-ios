import Domain
import Foundation
import MatrixRustSDK

public actor FoldersProxy: FoldersRepository {
  private let clientProxy: @Sendable () async -> ClientProxy?
  private let document: AccountDataDocument
  private let requiresSession: Bool

  public init(authentication: MatrixAuthenticationRepository) {
    clientProxy = { await authentication.clientProxy }
    let client: @Sendable () async -> Client? = { await authentication.clientProxy?.client }
    document = AccountDataDocument(
      eventType: FolderContent.accountDataType, access: SDKAccountDataAccess(client: client))
    requiresSession = true
  }

  init(access: any AccountDataAccess) {
    clientProxy = { nil }
    document = AccountDataDocument(eventType: FolderContent.accountDataType, access: access)
    requiresSession = false
  }

  static func syncFilter() -> [String: Any] {
    [
      "presence": ["types": [String]()],
      "account_data": ["types": [FolderContent.accountDataType]],
      "room": [
        "timeline": ["limit": 0],
        "state": ["types": [String]()],
        "ephemeral": ["types": [String]()],
        "account_data": ["types": [FolderContent.tagEventType]],
        "include_leave": false,
      ],
    ]
  }

  static func syncPath() -> String? {
    guard
      let data = try? JSONSerialization.data(withJSONObject: syncFilter(), options: .sortedKeys),
      let filter = String(data: data, encoding: .utf8),
      let encoded = filter.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    else { return nil }
    return "sync?timeout=0&filter=\(encoded)"
  }

  static func tagPath(userId: String, roomId: String, tag: String) -> String {
    "user/\(ClientServerRequest.encode(userId))/rooms/\(ClientServerRequest.encode(roomId))/tags/"
      + ClientServerRequest.encode(tag)
  }

  public func load() async throws(FoldersError) -> FolderState {
    guard let client = await clientProxy()?.client else { throw .notSignedIn }
    guard let path = Self.syncPath(),
      let request = ClientServerRequest.make(client: client, path: path),
      let response = await ClientServerRequest.object(request)
    else { throw .requestFailed }
    return FolderContent.state(fromSync: response)
  }

  public func save(_ shown: [Folder]) async throws(FoldersError) {
    if requiresSession {
      guard await clientProxy()?.client != nil else { throw .notSignedIn }
    }
    do {
      try await document.update(Self.folderChange(shown))
    } catch {
      DebugLog.failure("saveFolders", error)
      throw .requestFailed
    }
  }

  private nonisolated static func folderChange(_ shown: [Folder])
    -> @Sendable (AccountDataSnapshot) -> String?
  {
    { snapshot in
      let merged = merged(
        shown: shown, store: folders(in: snapshot.store), pending: folders(in: snapshot.pending),
        fresh: folders(in: snapshot.fresh))
      let content = FolderContent.write(merged, current: object(snapshot.fresh))
      guard let data = try? JSONSerialization.data(withJSONObject: content) else { return nil }
      return String(data: data, encoding: .utf8)
    }
  }

  private nonisolated static func merged(
    shown: [Folder], store: [Folder], pending: [Folder], fresh: [Folder]
  ) -> [Folder] {
    let storeIds = Set(store.filter(\.isUser).map(\.id))
    let pendingIds = Set(pending.filter(\.isUser).map(\.id))
    let shownIds = Set(shown.filter(\.isUser).map(\.id))
    var removed = storeIds.subtracting(shownIds)
    if shownIds.isSubset(of: pendingIds), shownIds != pendingIds {
      removed.formUnion(pendingIds.subtracting(shownIds))
    }
    let prepared = Folder.withHiddenBuiltins(shown)
    var users = prepared.filter(\.isUser)
    var seen = Set(users.map(\.id))
    for folder in fresh
    where folder.isUser && !seen.contains(folder.id) && !removed.contains(folder.id) {
      users.append(folder)
      seen.insert(folder.id)
    }
    return users + prepared.filter { !$0.isUser }
  }

  private nonisolated static func folders(in json: String?) -> [Folder] {
    FolderContent.read(object(json))
  }

  private nonisolated static func object(_ json: String?) -> [String: Any]? {
    guard let json, let data = json.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  public func apply(_ changes: [FolderTagChange]) async throws(FoldersError) {
    guard let client = await clientProxy()?.client else { throw .notSignedIn }
    guard let userId = try? client.userId() else { throw .requestFailed }
    var failed = false
    for change in changes {
      guard
        let request = ClientServerRequest.make(
          client: client,
          path: Self.tagPath(userId: userId, roomId: change.roomId, tag: change.tag),
          method: change.isIn ? "PUT" : "DELETE", json: change.isIn ? [:] : nil)
      else {
        failed = true
        continue
      }
      if await !ClientServerRequest.succeeds(request) { failed = true }
    }
    if failed { throw .requestFailed }
  }
}
