import Foundation
import Testing

@testable import AppShared

struct TemporaryFilesTests {
  @Test func directoriesArePerSlot() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "TemporaryFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = TemporaryFiles(root: root)
    let alice = try files.file(slot: "@alice:a", name: "a.bin")
    try Data("a".utf8).write(to: alice)
    try files.removeAll(for: "@bob:a")
    #expect(FileManager.default.fileExists(atPath: alice.path(percentEncoded: false)))
    try files.removeAll(for: "@alice:a")
    #expect(!FileManager.default.fileExists(atPath: alice.path(percentEncoded: false)))
  }

  @Test func removingAnAccountAlsoRemovesTheFilesWaitingToBeSent() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "TemporaryFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = TemporaryFiles(root: root)
    let picked = try files.file(slot: TemporaryFiles.outgoingSlot, name: "a.bin")
    try Data("a".utf8).write(to: picked)
    try files.removeAll(for: "@alice:a")
    #expect(!FileManager.default.fileExists(atPath: picked.path(percentEncoded: false)))
  }

  @Test func sweepDropsUnknownAndOldSlots() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "TemporaryFilesTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = TemporaryFiles(root: root)
    let known = try files.file(slot: "keep", name: "a.bin")
    try Data("a".utf8).write(to: known)
    let unknown = try files.file(slot: "drop", name: "a.bin")
    try Data("a".utf8).write(to: unknown)
    let stale = try files.file(slot: "old", name: "a.bin")
    try Data("a".utf8).write(to: stale)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 0)],
      ofItemAtPath: files.directory(for: "old").path(percentEncoded: false))
    try files.sweep(knownSlots: ["keep", "old"], now: Date(), maxAge: 60 * 60)
    #expect(FileManager.default.fileExists(atPath: known.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: unknown.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: stale.path(percentEncoded: false)))
  }
}
