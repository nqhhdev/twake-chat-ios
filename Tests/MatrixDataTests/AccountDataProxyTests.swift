import Domain
import Foundation
import Testing
import os

@testable import MatrixData

final class FakeAccountDataAccess: AccountDataAccess, @unchecked Sendable {
  private struct Documents {
    var store: [String: String] = [:]
    var server: [String: String] = [:]
  }

  private let documents = OSAllocatedUnfairLock(initialState: Documents())
  let readsStoreAsServer: Bool
  let pause: Duration

  init(readsStoreAsServer: Bool = false, pause: Duration = .milliseconds(20)) {
    self.readsStoreAsServer = readsStoreAsServer
    self.pause = pause
  }

  func setStore(_ eventType: String, _ json: String) {
    documents.withLock { $0.store[eventType] = json }
  }

  func setServer(_ eventType: String, _ json: String) {
    documents.withLock { $0.server[eventType] = json }
  }

  func serverJSON(_ eventType: String) -> String? {
    documents.withLock { $0.server[eventType] }
  }

  func storeJSON(_ eventType: String) -> String? {
    documents.withLock { $0.store[eventType] }
  }

  func storedAccountData(eventType: String) async -> String? {
    documents.withLock { $0.store[eventType] }
  }

  func serverAccountData(eventType: String) async -> AccountDataRead {
    if pause > .zero { try? await Task.sleep(for: pause) }
    let value = documents.withLock {
      readsStoreAsServer ? $0.store[eventType] : $0.server[eventType]
    }
    if let value { return .content(value) }
    return .missing
  }

  func setAccountData(eventType: String, content: String) async throws {
    if pause > .zero { try? await Task.sleep(for: pause) }
    documents.withLock { $0.server[eventType] = content }
  }
}

struct SavedMessagesAccountDataTests {
  private let type = SavedMessages.accountDataType

  @Test func twoSavesWithoutSyncKeepBoth() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: true)
    let proxy = SavedMessagesProxy(access: access)
    try await proxy.setSaved(true, roomId: "!r", eventId: "$a")
    try await proxy.setSaved(true, roomId: "!r", eventId: "$b")
    #expect(savedEventIds(access.serverJSON(type)) == ["$a", "$b"])
    #expect(access.storeJSON(type) == nil)
  }

  @Test func concurrentSavesKeepBoth() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: true)
    let proxy = SavedMessagesProxy(access: access)
    async let first: Void = proxy.setSaved(true, roomId: "!r", eventId: "$a")
    async let second: Void = proxy.setSaved(true, roomId: "!r", eventId: "$b")
    try await first
    try await second
    #expect(savedEventIds(access.serverJSON(type)) == ["$a", "$b"])
  }

  @Test func aWebEntrySurvivesALocalSave() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: false, pause: .zero)
    access.setStore(type, #"{"messages":[]}"#)
    access.setServer(
      type, #"{"messages":[{"roomId":"!w","eventId":"$web","savedAt":1}]}"#)
    let proxy = SavedMessagesProxy(access: access)
    try await proxy.setSaved(true, roomId: "!r", eventId: "$local")
    #expect(savedEventIds(access.serverJSON(type)) == ["$web", "$local"])
    #expect(access.storeJSON(type) == #"{"messages":[]}"#)
  }
}

struct FoldersAccountDataTests {
  private let type = FolderContent.accountDataType

  @Test func twoSavesWithoutSyncKeepBoth() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: true)
    let proxy = FoldersProxy(access: access)
    try await proxy.save([Folder(name: "A")])
    try await proxy.save([Folder(name: "B")])
    #expect(userFolderNames(access.serverJSON(type)) == ["A", "B"])
    #expect(access.storeJSON(type) == nil)
  }

  @Test func concurrentSavesKeepBoth() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: true)
    let proxy = FoldersProxy(access: access)
    async let first: Void = proxy.save([Folder(name: "A")])
    async let second: Void = proxy.save([Folder(name: "B")])
    try await first
    try await second
    #expect(userFolderNames(access.serverJSON(type)) == ["A", "B"])
  }

  @Test func aWebEntrySurvivesALocalSave() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: false, pause: .zero)
    access.setStore(type, #"{"folders":[]}"#)
    access.setServer(type, #"{"extra":1,"folders":[{"name":"Web","badge":"x"}]}"#)
    let proxy = FoldersProxy(access: access)
    try await proxy.save([Folder(name: "Local")])
    #expect(userFolderNames(access.serverJSON(type)) == ["Web", "Local"])
    let object = try #require(jsonObject(access.serverJSON(type)))
    #expect(object["extra"] as? Int == 1)
    let folders = try #require(object["folders"] as? [[String: Any]])
    #expect(folders.contains { $0["name"] as? String == "Web" && $0["badge"] as? String == "x" })
    #expect(access.storeJSON(type) == #"{"folders":[]}"#)
  }
}

struct ThreadPrefsAccountDataTests {
  private let type = ThreadPrefs.accountDataType

  @Test func twoSavesWithoutSyncKeepBoth() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: true)
    let proxy = ThreadPrefsProxy(access: access)
    try await proxy.setThreadPref(.follow, roomId: "!r", threadId: "$a")
    try await proxy.setThreadPref(.mute, roomId: "!r", threadId: "$b")
    #expect(threadIds(access.serverJSON(type)) == ["$a", "$b"])
    #expect(access.storeJSON(type) == nil)
  }

  @Test func concurrentSavesKeepBoth() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: true)
    let proxy = ThreadPrefsProxy(access: access)
    async let first: Void = proxy.setThreadPref(.follow, roomId: "!r", threadId: "$a")
    async let second: Void = proxy.setThreadPref(.mute, roomId: "!r", threadId: "$b")
    try await first
    try await second
    #expect(threadIds(access.serverJSON(type)) == ["$a", "$b"])
  }

  @Test func aWebEntrySurvivesALocalSave() async throws {
    let access = FakeAccountDataAccess(readsStoreAsServer: false, pause: .zero)
    access.setStore(type, #"{"threads":[]}"#)
    access.setServer(
      type, #"{"threads":[{"roomId":"!w","threadId":"$web","pref":"follow"}]}"#)
    let proxy = ThreadPrefsProxy(access: access)
    try await proxy.setThreadPref(.follow, roomId: "!r", threadId: "$local")
    #expect(threadIds(access.serverJSON(type)) == ["$web", "$local"])
    #expect(access.storeJSON(type) == #"{"threads":[]}"#)
  }
}

private func savedEventIds(_ json: String?) -> Set<String> {
  Set(SavedMessages.refs(fromJSON: json.flatMap { Data($0.utf8) }).map(\.eventId))
}

private func userFolderNames(_ json: String?) -> Set<String> {
  Set(FolderContent.read(jsonObject(json)).filter(\.isUser).map(\.name))
}

private func threadIds(_ json: String?) -> Set<String> {
  Set(ThreadPrefs.entries(fromJSON: json.flatMap { Data($0.utf8) }).map(\.threadId))
}

private func jsonObject(_ json: String?) -> [String: Any]? {
  guard let json else { return nil }
  return try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
}
