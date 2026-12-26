import AppShared
import Domain
import Foundation
import MatrixData
import Room
import Testing
import os

@testable import TwakeChat

@MainActor
struct RestoredAccountWiringTests {
  @Test
  func theAppReportsAListedAccountThatHasNoSessionAndNoStore() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "RestoredAccountWiringTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let accessGroup = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    let registry = AccountRegistry(containerURL: folder)
    let slot = AccountSlot.fresh()
    let userId = "@\(slot.id):example.org"
    registry.update { _ = $0.add(userId: userId, slot: slot) }
    let composition = AppComposition(
      registry: registry, accessGroup: accessGroup, appLock: AppLock(shared: .inAppGroup()),
      badges: nil, calls: nil)
    let changes = OSAllocatedUnfairLock(initialState: [SessionChange]())
    let root = composition.root(for: slot) { change in changes.withLock { $0.append(change) } }

    await root.start()

    #expect(
      changes.withLock { $0 } == [.storeMissing(userId: userId), .signedOut(userId: userId)])
    await root.retire()
  }

  @Test
  func theAppLeavesTheCallListOutOfBackups() throws {
    let files = FileManager.default
    let folder = try #require(
      files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = CallHistoryFileStore(fileURL: folder.appending(path: "call-history.json")).fileURL
    let existing = try? Data(contentsOf: file)
    try (existing ?? Data("[]".utf8)).write(to: file, options: .atomic)
    defer { if existing == nil { try? files.removeItem(at: file) } }
    let composition = AppComposition(
      registry: AccountRegistry(containerURL: folder.appending(path: "none")), accessGroup: "",
      appLock: AppLock(shared: .inAppGroup()), badges: nil, calls: nil)

    _ = composition.callCenter()

    let values = try URL(filePath: file.path(percentEncoded: false))
      .resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }
}
