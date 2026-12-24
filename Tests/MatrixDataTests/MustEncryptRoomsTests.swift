import Foundation
import Testing

@testable import MatrixData

struct MustEncryptRoomsTests {
  private let file = FileManager.default.temporaryDirectory
    .appending(path: "must-encrypt-\(UUID().uuidString).json", directoryHint: .notDirectory)

  @Test func aMarkStaysUntilItIsRemoved() throws {
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(!MustEncryptRooms(file: file).contains("!a:example.org"))
    try MustEncryptRooms(file: file).add("!a:example.org")
    try MustEncryptRooms(file: file).add("!b:example.org")
    #expect(MustEncryptRooms(file: file).contains("!a:example.org"))
    MustEncryptRooms(file: file).remove("!a:example.org")
    #expect(!MustEncryptRooms(file: file).contains("!a:example.org"))
    #expect(MustEncryptRooms(file: file).contains("!b:example.org"))
  }

  @Test func marksThatCannotBeReadHoldEveryRoom() throws {
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("not json".utf8).write(to: file)
    #expect(MustEncryptRooms(file: file).contains("!a:example.org"))
  }
}
