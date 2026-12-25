import CryptoKit
import Domain
import Foundation
import Testing

@testable import MatrixData

struct NotificationThumbnailDecryptionTests {
  private static func bytes(_ hex: String) -> Data {
    var data = Data()
    var rest = Substring(hex)
    while !rest.isEmpty {
      data.append(UInt8(rest.prefix(2), radix: 16) ?? 0)
      rest = rest.dropFirst(2)
    }
    return data
  }

  private let key = bytes("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")
  private let iv = bytes("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
  private let cipher = bytes(
    "601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5")
  private let plain = bytes("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51")

  private func decrypt(sha256: Data) throws -> Data {
    let directory = FileManager.default.temporaryDirectory.appending(
      path: "decrypt-369-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let input = directory.appending(path: "input")
    let output = directory.appending(path: "output")
    try cipher.write(to: input)
    try Data().write(to: output)
    try NotificationThumbnailDecryption.decrypt(
      input, to: output, with: .init(key: key, iv: iv, sha256: sha256))
    return try Data(contentsOf: output)
  }

  @Test func theNISTVectorDecrypts() throws {
    #expect(try decrypt(sha256: Data(SHA256.hash(data: cipher))) == plain)
  }

  @Test func aWrongHashIsRefused() {
    #expect(throws: (any Error).self) { try decrypt(sha256: Data(count: 32)) }
  }
}
