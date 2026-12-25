import CryptoKit
import Darwin
import Domain
import Foundation
import Synchronization
import Testing

@testable import MatrixData

struct MediaUploadTests {
  private final class Server: Sendable {
    struct Sent {
      let request: URLRequest
      let file: URL
      let bytes: Data
    }

    private let answers: Mutex<[(Int, String)]>
    private let log = Mutex<[Sent]>([])
    private let paused = Mutex<[Duration]>([])
    private let renewed = Mutex(0)

    init(_ answers: [(Int, String)] = []) {
      self.answers = Mutex(answers)
    }

    var sent: [Sent] { log.withLock { $0 } }
    var pauses: [Duration] { paused.withLock { $0 } }
    var renewals: Int { renewed.withLock { $0 } }

    var uploader: MediaUpload {
      MediaUpload(
        account: {
          MediaUpload.Account(
            homeserver: "https://example.org/", accessToken: "token\(self.renewals)")
        },
        renew: { self.renewed.withLock { $0 += 1 } },
        transport: { request, file, _ in
          let bytes = try Data(contentsOf: file)
          self.log.withLock { $0.append(Sent(request: request, file: file, bytes: bytes)) }
          let (status, body) = self.answers.withLock {
            $0.isEmpty ? (200, #"{"content_uri":"mxc://example.org/abc"}"#) : $0.removeFirst()
          }
          let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
          return (Data(body.utf8), response)
        },
        pause: { duration in self.paused.withLock { $0.append(duration) } })
    }
  }

  private let plain = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 9) })

  @Test func aClearFileIsPostedFromDiskAsItIs() async throws {
    let (folder, source) = try file(plain)
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = Server()
    let media = try await TimelineProxy.upload(
      source, mimeType: "image/jpeg", encrypted: false, uploader: server.uploader, progress: nil)
    guard case .url(let url) = media else {
      Issue.record("sent as an encrypted file")
      return
    }
    #expect(url == "mxc://example.org/abc")
    let sent = try #require(server.sent.first)
    #expect(sent.file == source)
    #expect(sent.bytes == plain)
    #expect(sent.request.httpMethod == "POST")
    #expect(
      sent.request.url?.absoluteString == "https://example.org/_matrix/media/v3/upload")
    #expect(sent.request.httpBody == nil)
    #expect(sent.request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
    #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer token0")
  }

  @Test func anEncryptedUploadDecryptsBackWithTheKeyOfItsEvent() async throws {
    let (folder, source) = try file(plain)
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = Server()
    let media = try await TimelineProxy.upload(
      source, mimeType: "image/jpeg", encrypted: true, uploader: server.uploader, progress: nil)
    guard case .file(let object) = media else {
      Issue.record("sent in the clear")
      return
    }
    let sent = try #require(server.sent.first)
    #expect(
      sent.request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
    let jwk = try #require(object["key"] as? [String: Any])
    let key = try decoded(try #require(jwk["k"] as? String))
    let iv = try decoded(try #require(object["iv"] as? String))
    let hashes = try #require(object["hashes"] as? [String: String])
    #expect(try decoded(try #require(hashes["sha256"])) == Data(SHA256.hash(data: sent.bytes)))
    #expect(try AttachmentCrypto.ctr(sent.bytes, key: key, iv: iv) == plain)
    let same = try AttachmentCrypto.encrypt(plain, key: key, iv: iv)
      .file(url: "mxc://example.org/abc")
    #expect(NSDictionary(dictionary: object) == NSDictionary(dictionary: same))
    #expect(try contents(of: folder) == ["plain"])
  }

  @Test(arguments: [
    (403, TimelineError.forbidden), (413, TimelineError.tooLarge),
    (500, TimelineError.requestFailed),
  ])
  func aRefusedItemFailsAndLeavesNoEncryptedFile(status: Int, error: TimelineError) async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = Server([(status, "{}")])
    await #expect(throws: error) {
      _ = try await TimelineProxy.upload(
        source, mimeType: "image/jpeg", encrypted: true, uploader: server.uploader, progress: nil)
    }
    #expect(server.sent.count == 1)
    #expect(try contents(of: folder) == ["plain"])
    _ = try await TimelineProxy.upload(
      source, mimeType: "image/jpeg", encrypted: true, uploader: server.uploader, progress: nil)
    #expect(server.sent.count == 2)
  }

  @Test func anExpiredTokenIsRenewedOnce() async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = Server([(401, "{}")])
    _ = try await server.uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    #expect(server.renewals == 1)
    #expect(
      server.sent.map { $0.request.value(forHTTPHeaderField: "Authorization") }
        == ["Bearer token0", "Bearer token1"])
    let refused = Server([(401, "{}"), (401, "{}")])
    await #expect(throws: TimelineError.requestFailed) {
      _ = try await refused.uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    }
    #expect(refused.sent.count == 2)
  }

  @Test func aBusyServerIsAskedAgainAndOnlySoOften() async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = Server([(429, #"{"retry_after_ms":1500}"#), (503, "")])
    _ = try await server.uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    #expect(server.sent.count == 3)
    #expect(server.pauses == [.seconds(1.5), .seconds(2)])
    let busy = Server([(429, "{}"), (429, "{}"), (429, "{}")])
    await #expect(throws: TimelineError.requestFailed) {
      _ = try await busy.uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    }
    #expect(busy.sent.count == 3)
  }

  @Test func aCancelledUploadStopsAndLeavesNoEncryptedFile() async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    var uploader = Server().uploader
    uploader.transport = { _, _, _ in
      withUnsafeCurrentTask { $0?.cancel() }
      throw URLError(.cancelled)
    }
    let cancelled = uploader
    let task = Task {
      _ = try await TimelineProxy.upload(
        source, mimeType: "image/jpeg", encrypted: true, uploader: cancelled, progress: nil)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try contents(of: folder) == ["plain"])
  }

  @Test func aBigFileIsNeverHeldInMemory() async throws {
    let size: UInt64 = 256 << 20
    let (folder, source) = try file(Data())
    defer { try? FileManager.default.removeItem(at: folder) }
    let handle = try FileHandle(forWritingTo: source)
    try handle.truncate(atOffset: size)
    try handle.close()
    var uploader = Server().uploader
    uploader.transport = { request, file, _ in
      let attributes = try FileManager.default.attributesOfItem(
        atPath: file.path(percentEncoded: false))
      #expect((attributes[.size] as? NSNumber)?.uint64Value == size)
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
      return (Data(#"{"content_uri":"mxc://example.org/big"}"#.utf8), response)
    }
    let start = Self.footprint()
    let peak = Mutex(start)
    let sampling = Task.detached {
      while !Task.isCancelled {
        let now = Self.footprint()
        peak.withLock { $0 = max($0, now) }
        try? await Task.sleep(for: .milliseconds(2))
      }
    }
    _ = try await TimelineProxy.upload(
      source, mimeType: "video/mp4", encrypted: true, uploader: uploader, progress: nil)
    sampling.cancel()
    await sampling.value
    #expect(peak.withLock { $0 } - start < size / 2)
  }

  private static func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return info.phys_footprint
  }

  private func file(_ bytes: Data) throws -> (URL, URL) {
    let folder = FileManager.default.temporaryDirectory.appending(path: "upload-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let source = folder.appending(path: "plain")
    try bytes.write(to: source)
    return (folder, source)
  }

  private func contents(of folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
  }

  private func decoded(_ base64: String) throws -> Data {
    let standard = base64.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let padding = String(repeating: "=", count: (4 - standard.count % 4) % 4)
    return try #require(Data(base64Encoded: standard + padding))
  }
}
