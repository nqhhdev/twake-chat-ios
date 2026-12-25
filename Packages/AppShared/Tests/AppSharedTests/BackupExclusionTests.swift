import Foundation
import Testing

@testable import AppShared

struct BackupExclusionTests {
  private let root: URL
  private let registry: AccountRegistry
  private let files = FileManager.default

  init() {
    root = FileManager.default.temporaryDirectory.appending(
      path: "BackupExclusionTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: root)
  }

  private func cleanUp() {
    try? files.removeItem(at: root)
  }

  private func isExcluded(_ url: URL) throws -> Bool {
    let fresh = URL(filePath: url.path(percentEncoded: false))
    return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
      == true
  }

  @Test
  func theStoresOfEverySlotAreExcludedAndTheAccountListIsNot() throws {
    defer { cleanUp() }
    let legacy = registry.storeDirectory(for: .legacy)
    let extra = registry.storeDirectory(for: .fresh())
    try files.createDirectory(at: legacy, withIntermediateDirectories: true)
    try files.createDirectory(at: extra, withIntermediateDirectories: true)
    try registry.save(AccountList())

    registry.excludeStoresFromBackup()

    #expect(try isExcluded(legacy))
    #expect(try isExcluded(extra.deletingLastPathComponent().deletingLastPathComponent()))
    #expect(try !isExcluded(registry.fileURL))
  }

  @Test
  func markingCreatesNoStore() {
    defer { cleanUp() }
    registry.excludeStoresFromBackup()

    #expect(!files.fileExists(atPath: root.path(percentEncoded: false)))
  }

  @Test
  func theSharedFolderIsExcludedEveryTimeItIsMadeAgain() throws {
    defer { cleanUp() }
    let inbox = SharedInbox(root: root.appending(path: "Shared", directoryHint: .isDirectory))

    let first = try inbox.begin()
    #expect(try isExcluded(first))
    let second = try inbox.begin()
    #expect(try isExcluded(second))
  }

  @Test
  func aStoreWithFilesIsPresentAndOneWithoutIsMissing() throws {
    defer { cleanUp() }
    let store = registry.storeDirectory(for: .legacy)
    let data = store.appending(path: "data", directoryHint: .isDirectory)
    #expect(StorePresence.of(store) == .missing)

    try files.createDirectory(at: data, withIntermediateDirectories: true)
    #expect(StorePresence.of(store) == .missing)

    try Data("x".utf8).write(to: data.appending(path: "file"))
    #expect(StorePresence.of(store) == .present)
  }

  @Test
  func aStoreThatCannotBeListedIsNotMissing() throws {
    defer { cleanUp() }
    let store = registry.storeDirectory(for: .legacy)
    let data = store.appending(path: "data", directoryHint: .isDirectory)
    try files.createDirectory(at: data, withIntermediateDirectories: true)
    let path = data.path(percentEncoded: false)
    try files.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
    defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }

    #expect(StorePresence.of(store) == .unreadable)
  }
}
