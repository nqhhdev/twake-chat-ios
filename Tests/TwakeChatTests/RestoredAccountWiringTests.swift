import AppShared
import Domain
import Foundation
import MatrixData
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
}
