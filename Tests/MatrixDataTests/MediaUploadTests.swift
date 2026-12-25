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

  @Test(arguments: [("31", nil), (nil, 31_000), ("120", 1000)] as [(String?, Int?)])
  func aWaitLongerThanTheLimitFailsTheItem(header: String?, milliseconds: Int?) async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    var uploader = Server().uploader
    let calls = Mutex(0)
    uploader.transport = { request, _, _ in
      calls.withLock { $0 += 1 }
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 429, httpVersion: nil,
        headerFields: header.map { ["Retry-After": $0] })!
      let body = milliseconds.map { #"{"retry_after_ms":\#($0)}"# } ?? "{}"
      return (Data(body.utf8), response)
    }
    await #expect(throws: TimelineError.requestFailed) {
      _ = try await uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    }
    #expect(calls.withLock { $0 } == 1)
  }

  @Test func aRetryAfterHeaderIsHonoured() async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = Server()
    var uploader = server.uploader
    let calls = Mutex(0)
    let answer = uploader.transport
    uploader.transport = { request, file, delegate in
      let first = calls.withLock { calls in
        calls += 1
        return calls == 1
      }
      guard first else { return try await answer(request, file, delegate) }
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 503, httpVersion: nil, headerFields: ["Retry-After": "7"])!
      return (Data(), response)
    }
    _ = try await uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    #expect(server.pauses == [.seconds(7)])
  }

  @Test(arguments: [nil, 502, 504] as [Int?])
  func aBodySentWholeIsNotSentAgainWithoutARefusal(status: Int?) async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let calls = Mutex(0)
    var uploader = Server().uploader
    uploader.transport = { request, _, delegate in
      calls.withLock { $0 += 1 }
      #expect(request.timeoutInterval == MediaUpload.answerTimeout)
      let task = URLSession.shared.dataTask(with: request)
      delegate.urlSession?(
        .shared, task: task, didSendBodyData: 7, totalBytesSent: 7, totalBytesExpectedToSend: 7)
      guard let status else { throw URLError(.timedOut) }
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (Data(), response)
    }
    await #expect(throws: TimelineError.requestFailed) {
      _ = try await uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    }
    #expect(calls.withLock { $0 } == 1)
  }

  @Test func closingTheAccountCancelsTheUploadAndNothingMoreIsSent() async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = UploadGate()
    let calls = Mutex(0)
    var uploader = Server().uploader
    uploader.gate = gate
    uploader.transport = { _, _, _ in
      calls.withLock { $0 += 1 }
      try await Task.sleep(for: .seconds(600))
      throw URLError(.timedOut)
    }
    let running = uploader
    let task = Task {
      _ = try await TimelineProxy.upload(
        source, mimeType: "image/jpeg", encrypted: true, uploader: running, progress: nil)
    }
    while calls.withLock({ $0 }) == 0 { await Task.yield() }
    gate.close()
    await #expect(throws: CancellationError.self) { try await task.value }
    await #expect(throws: CancellationError.self) {
      _ = try await running.upload(source, mimeType: "image/jpeg", progress: nil)
    }
    #expect(throws: CancellationError.self) { try gate.check() }
    #expect(calls.withLock { $0 } == 1)
    #expect(try contents(of: folder) == ["plain"])
  }

  @Test(arguments: [
    ([false, false], [false]), ([false, true], [false, true]), ([true, true], [true]),
  ])
  func aRoomEncryptedDuringTheUploadGetsASealedCopy(states: [Bool], uploads: [Bool])
    async throws
  {
    var read = states
    var made: [Bool] = []
    let last = try await TimelineProxy.uploadedForRoom(
      isEncrypted: { read.removeFirst() },
      upload: { encrypted in
        made.append(encrypted)
        return encrypted
      })
    #expect(made == uploads)
    #expect(last == uploads.last)
  }

  @Test func aRealSessionPostsTheFileRenewsTheTokenAndFollowsNoRedirect() async throws {
    let (folder, source) = try file(Data("picture".utf8))
    defer { try? FileManager.default.removeItem(at: folder) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Stub.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let server = Server()
    var uploader = server.uploader
    uploader.transport = MediaUpload.transport(over: session)
    Stub.answers.withLock { $0 = [401, 200] }
    let uri = try await uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    #expect(uri == "mxc://example.org/stub")
    let posted = Stub.requests.withLock { $0 }
    #expect(posted.map(\.httpMethod) == ["POST", "POST"])
    #expect(
      posted.map { $0.url?.absoluteString }
        == Array(repeating: "https://example.org/_matrix/media/v3/upload", count: 2))
    #expect(
      posted.map { $0.value(forHTTPHeaderField: "Authorization") }
        == ["Bearer token0", "Bearer token1"])
    Stub.requests.withLock { $0 = [] }
    Stub.answers.withLock { $0 = [307, 200] }
    await #expect(throws: TimelineError.requestFailed) {
      _ = try await uploader.upload(source, mimeType: "image/jpeg", progress: nil)
    }
    #expect(Stub.requests.withLock { $0 }.map { $0.url?.host() } == ["example.org"])
  }

  private final class Stub: URLProtocol {
    static let answers = Mutex<[Int]>([])
    static let requests = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      Self.requests.withLock { $0.append(request) }
      let status = Self.answers.withLock { $0.isEmpty ? 500 : $0.removeFirst() }
      let elsewhere = URL(string: "https://elsewhere.example/upload")!
      let response = HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil,
        headerFields: status == 307 ? ["Location": elsewhere.absoluteString] : nil)!
      if status == 307 {
        var moved = request
        moved.url = elsewhere
        client?.urlProtocol(self, wasRedirectedTo: moved, redirectResponse: response)
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(#"{"content_uri":"mxc://example.org/stub"}"#.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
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
