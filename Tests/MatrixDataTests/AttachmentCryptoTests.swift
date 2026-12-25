import AppShared
import CryptoKit
import Domain
import Foundation
import Testing

@testable import MatrixData

struct AttachmentCryptoTests {
  private let key = Data((0..<32).map { UInt8($0) })
  private let iv = Data([1, 2, 3, 4, 5, 6, 7, 8]) + Data(count: 8)

  @Test func aesCtrMatchesOpenSsl() throws {
    let sealed = try AttachmentCrypto.encrypt(Data("Hello, Matrix album!".utf8), key: key, iv: iv)
    #expect(sealed.data.base64EncodedString() == "LQcXvUjYdSzujaKZ+f9M2IbULp0=")
  }

  @Test(arguments: [0, 1, 1023, 1024, 1025, 5 * 1024 + 7, 10 * 1024 * 1024 + 13])
  func encryptingFromFileToFileGivesTheSameBytesAndHash(size: Int) throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let plain = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    let source = folder.appending(path: "plain")
    let destination = folder.appending(path: "sealed")
    try plain.write(to: source)
    let whole = try AttachmentCrypto.encrypt(plain, key: key, iv: iv)
    let sealed = try AttachmentCrypto.encrypt(
      file: source, to: destination, key: key, iv: iv, chunkSize: 1024)
    #expect(try Data(contentsOf: destination) == whole.data)
    #expect(sealed.sha256 == Data(SHA256.hash(data: whole.data)))
    let chunked = sealed.file(url: "mxc://example.org/abc")
    let inMemory = whole.file(url: "mxc://example.org/abc")
    #expect(chunked["hashes"] as? [String: String] == inMemory["hashes"] as? [String: String])
    #expect(chunked["iv"] as? String == inMemory["iv"] as? String)
  }

  @Test func everyFileGetsItsOwnKeyAndIvAndDecrypts() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let plain = Data((0..<5000).map { UInt8($0 % 251) })
    let source = folder.appending(path: "plain")
    try plain.write(to: source)
    let first = try AttachmentCrypto.encrypt(file: source, to: folder.appending(path: "one"))
    let second = try AttachmentCrypto.encrypt(file: source, to: folder.appending(path: "two"))
    #expect(first.key != second.key)
    #expect(first.iv != second.iv)
    #expect(first.iv.suffix(8) == Data(count: 8))
    let bytes = try Data(contentsOf: folder.appending(path: "one"))
    #expect(bytes != plain)
    #expect(try AttachmentCrypto.ctr(bytes, key: first.key, iv: first.iv) == plain)
  }

  @Test func theLaunchSweepRemovesEveryAccountsLeftoverFiles() {
    #expect(
      OutgoingFiles.directory.standardizedFileURL.path.hasPrefix(
        TemporaryFiles().root.standardizedFileURL.path))
  }

  @Test(arguments: [1, -1])
  func aSourceThatChangesSizeWhileBeingEncryptedIsRefused(change: Int) throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "plain")
    let destination = folder.appending(path: "sealed")
    try Data(count: 4096).write(to: source)
    var isChanged = false
    #expect(throws: AttachmentCrypto.Failure.incomplete) {
      try AttachmentCrypto.encrypt(
        file: source, to: destination, key: key, iv: iv, chunkSize: 1024
      ) {
        guard !isChanged else { return }
        isChanged = true
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: UInt64(4096 + change * 1024))
        try handle.close()
      }
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
  }

  @Test(arguments: [true, false])
  func theSealedCopyIsDeletedWhetherTheUploadSucceedsOrNot(succeeds: Bool) async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "plain")
    try Data("Hello".utf8).write(to: source)
    let upload = {
      try await TimelineProxy.withSealedCopy(of: source) { _, sealed in
        #expect(try Data(contentsOf: sealed).count == 5)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        if !succeeds { throw CancellationError() }
      }
    }
    if succeeds {
      try await upload()
    } else {
      await #expect(throws: CancellationError.self) { try await upload() }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["plain"])
  }

  @Test func anUnreadableSourceLeavesNoEncryptedFile() throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let destination = folder.appending(path: "sealed")
    #expect(throws: (any Error).self) {
      try AttachmentCrypto.encrypt(file: folder.appending(path: "missing"), to: destination)
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
  }

  @Test func aCancelledEncryptionLeavesNoEncryptedFile() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "plain")
    let destination = folder.appending(path: "sealed")
    try Data(count: 4096).write(to: source)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      _ = try AttachmentCrypto.encrypt(file: source, to: destination)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
  }

  private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "crypto-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  @Test func theFileObjectFollowsTheMatrixAttachmentFormat() throws {
    let sealed = try AttachmentCrypto.encrypt(Data("Hello, Matrix album!".utf8), key: key, iv: iv)
    let file = sealed.file(url: "mxc://example.org/abc")
    #expect(file["url"] as? String == "mxc://example.org/abc")
    #expect(file["v"] as? String == "v2")
    #expect(file["iv"] as? String == "AQIDBAUGBwgAAAAAAAAAAA")
    #expect(
      (file["hashes"] as? [String: String])?["sha256"]
        == "IoWbLPu+NeJyMS9cgfCFTEMjiCMvN0el0/B4dMessDM")
    let jwk = try #require(file["key"] as? [String: Any])
    #expect(jwk["alg"] as? String == "A256CTR")
    #expect(jwk["kty"] as? String == "oct")
    #expect(jwk["ext"] as? Bool == true)
    #expect(jwk["key_ops"] as? [String] == ["encrypt", "decrypt"])
    #expect(jwk["k"] as? String == "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
  }

  @Test func aWrongKeyLengthIsRefused() {
    #expect(throws: AttachmentCrypto.Failure.self) {
      try AttachmentCrypto.ctr(Data([1]), key: Data(count: 16), iv: Data(count: 16))
    }
  }
}

struct AlbumItemContentTests {
  private func item(caption: String? = nil, isVideo: Bool = false) -> AlbumItemContent.Item {
    AlbumItemContent.Item(
      isVideo: isVideo, filename: "IMG_1.jpg", caption: caption, mimeType: "image/jpeg",
      size: 1000, width: 400, height: 300, blurhash: "LKO2", duration: isVideo ? 2.5 : nil,
      media: .url("mxc://example.org/a"), thumbnail: .file(["url": "mxc://example.org/t"]),
      thumbnailInfo: ["mimetype": "image/jpeg", "w": 80, "h": 60, "size": 10])
  }

  @Test func eachPictureCarriesTheBatchKeyAndItsMedia() {
    let content = AlbumItemContent.content(item(), batchId: "b1", replyTo: nil, threadRoot: nil)
    #expect(content["app.twake.chat.batch"] as? String == "b1")
    #expect(content["msgtype"] as? String == "m.image")
    #expect(content["body"] as? String == "IMG_1.jpg")
    #expect(content["filename"] as? String == "IMG_1.jpg")
    #expect(content["url"] as? String == "mxc://example.org/a")
    #expect(content["m.relates_to"] == nil)
    let info = content["info"] as? [String: Any]
    #expect(info?["w"] as? UInt64 == 400)
    #expect(info?["mimetype"] as? String == "image/jpeg")
    #expect(info?["xyz.amorgan.blurhash"] as? String == "LKO2")
    #expect((info?["thumbnail_file"] as? [String: Any])?["url"] as? String == "mxc://example.org/t")
  }

  @Test func theCaptionIsTheBodyAndTheReplyIsKept() {
    let content = AlbumItemContent.content(
      item(caption: " Our trip "), batchId: "b1", replyTo: "$q", threadRoot: nil)
    #expect(content["body"] as? String == "Our trip")
    #expect(content["filename"] as? String == "IMG_1.jpg")
    let relation = content["m.relates_to"] as? [String: Any]
    #expect((relation?["m.in_reply_to"] as? [String: Any])?["event_id"] as? String == "$q")
  }

  @Test func aVideoInAThreadSaysItsDurationAndThread() {
    let content = AlbumItemContent.content(
      item(isVideo: true), batchId: "b1", replyTo: nil, threadRoot: "$root")
    #expect(content["msgtype"] as? String == "m.video")
    #expect((content["info"] as? [String: Any])?["duration"] as? Int == 2500)
    let relation = content["m.relates_to"] as? [String: Any]
    #expect(relation?["rel_type"] as? String == "m.thread")
    #expect(relation?["event_id"] as? String == "$root")
    #expect(relation?["is_falling_back"] as? Bool == true)
  }
}
