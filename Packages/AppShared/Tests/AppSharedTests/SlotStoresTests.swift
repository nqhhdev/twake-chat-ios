import Foundation
import Testing

@testable import AppShared

struct SlotStoresTests {
  private let root: URL
  private let registry: AccountRegistry
  private let files = FileManager.default

  init() {
    root = FileManager.default.temporaryDirectory.appending(
      path: "SlotStoresTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    registry = AccountRegistry(containerURL: root.appending(path: "Group"))
  }

  private func cleanUp() {
    try? files.removeItem(at: root)
  }

  private func makeDirectory(_ url: URL) throws {
    try files.createDirectory(at: url, withIntermediateDirectories: true)
  }

  private var accounts: URL {
    registry.containerURL.appending(path: "Library/Application Support/TwakeChat/Accounts")
  }

  @Test
  func theFirstSlotAndEveryExtraSlotWithAStoreAreFound() throws {
    defer { cleanUp() }
    let extra = AccountSlot.fresh()
    try makeDirectory(registry.storeDirectory(for: .legacy))
    try makeDirectory(registry.storeDirectory(for: extra))

    #expect(registry.slotsWithStores() == [.legacy, extra])
  }

  @Test
  func nothingIsFoundInAnEmptyContainer() {
    #expect(registry.slotsWithStores().isEmpty)
  }

  @Test(arguments: [
    "notes", "8D5C1E0A-7C3B-4B53-9F0E-2A4D6C8B1F10", "8d5c1e0a7c3b4b539f0e2a4d6c8b1f10", "legacy",
  ])
  func aFolderTheAppDidNotNameIsNotASlot(name: String) throws {
    defer { cleanUp() }
    try makeDirectory(accounts.appending(path: "\(name)/SDK"))

    #expect(registry.slotsWithStores().isEmpty)
  }

  @Test
  func aSlotFolderWithoutAStoreFolderIsNotFound() throws {
    defer { cleanUp() }
    let slot = AccountSlot.fresh()
    try makeDirectory(accounts.appending(path: "\(slot.id)/Other"))
    try Data().write(to: accounts.appending(path: "\(slot.id)/SDK"))

    #expect(registry.slotsWithStores().isEmpty)
  }

  @Test(arguments: ["slot", "store", "accounts"])
  func aLinkIsNeverFollowed(link: String) throws {
    defer { cleanUp() }
    let slot = AccountSlot.fresh()
    let outside = root.appending(path: "Outside")
    let linked: URL
    let target: URL
    switch link {
    case "slot":
      try makeDirectory(outside.appending(path: "SDK"))
      (linked, target) = (accounts.appending(path: slot.id), outside)
    case "store":
      try makeDirectory(outside)
      (linked, target) = (accounts.appending(path: "\(slot.id)/SDK"), outside)
    default:
      try makeDirectory(outside.appending(path: "\(slot.id)/SDK"))
      (linked, target) = (accounts, outside)
    }
    try makeDirectory(linked.deletingLastPathComponent())
    try files.createSymbolicLink(at: linked, withDestinationURL: target)

    #expect(registry.slotsWithStores().isEmpty)
  }
}
