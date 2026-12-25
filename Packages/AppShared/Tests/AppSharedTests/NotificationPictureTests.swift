import Foundation
import Testing

@testable import AppShared

private final class DeadlineClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    let offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let lock = NSLock()
  private var isExpired = false
  private var sleepers: [UUID: CheckedContinuation<Void, any Error>] = [:]
  private var asked: [Duration] = []

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }
  var deadlines: [Duration] { lock.withLock { asked } }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        lock.withLock {
          asked.append(deadline.offset)
          if isExpired {
            continuation.resume()
          } else if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
          } else {
            sleepers[id] = continuation
          }
        }
      }
    } onCancel: {
      lock.withLock { sleepers.removeValue(forKey: id) }?.resume(throwing: CancellationError())
    }
  }

  func expire() {
    let due = lock.withLock {
      isExpired = true
      defer { sleepers = [:] }
      return Array(sleepers.values)
    }
    for continuation in due { continuation.resume() }
  }
}

private final class FakeDownloader: PictureDownloading, @unchecked Sendable {
  private let lock = NSLock()
  private var written: [Bool] = []
  private var asked = 0
  var status = 200
  var mimeType: String? = "image/jpeg"
  var expectedLength: Int64 = -1
  var chunks: [Data] = [Data([1, 2, 3])]
  var failure: (any Error)?
  var hangs: (@Sendable () -> Void)?

  var results: [Bool] { lock.withLock { written } }
  var requests: Int { lock.withLock { asked } }

  func download(_ request: URLRequest, into sink: PictureSink) async throws {
    lock.withLock { asked += 1 }
    guard sink.begin(status: status, mimeType: mimeType, expectedLength: expectedLength) else {
      return
    }
    for chunk in chunks {
      let accepted = sink.write(chunk)
      lock.withLock { written.append(accepted) }
    }
    if let hangs {
      hangs()
      try await Task.sleep(for: .seconds(3600))
    }
    if let failure { throw failure }
  }
}

struct NotificationPictureLoaderTests {
  private let directory = FileManager.default.temporaryDirectory.appending(
    path: "picture-369-\(UUID().uuidString)", directoryHint: .isDirectory)
  private let downloader = FakeDownloader()
  private let clock = DeadlineClock()
  private let request = URLRequest(url: URL(filePath: "/picture"))

  private func load(
    cap: Int = 10, appLockIsOn: Bool? = false, budgetLeft: Duration = .seconds(20),
    mimeType: String? = nil, transform: (@Sendable (URL, URL) throws -> Void)? = nil
  ) async -> URL? {
    await NotificationPictureLoader(
      downloader: downloader, clock: clock, directory: directory, byteCap: cap
    ).load(
      request, mimeType: mimeType, appLockIsOn: appLockIsOn, budgetLeft: budgetLeft,
      transform: transform)
  }

  private var files: [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
      ?? []
  }

  @Test func aPictureUnderTheCapIsAFileWithItsExtension() async throws {
    let file = try #require(await load())
    #expect(file.pathExtension == "jpg")
    #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
    #expect(files == [file.lastPathComponent])
    #expect(clock.deadlines.allSatisfy { $0 == .seconds(5) })
  }

  @Test func theCapStopsTheDownloadInTheMiddle() async {
    downloader.chunks = [Data(count: 6), Data(count: 6), Data(count: 1)]
    #expect(await load() == nil)
    #expect(downloader.results == [true, false, false])
    #expect(files.isEmpty)
  }

  @Test func aLengthOverTheCapIsRefusedBeforeAByteIsWritten() async {
    downloader.expectedLength = 11
    #expect(await load() == nil)
    #expect(downloader.results.isEmpty)
    #expect(files.isEmpty)
  }

  @Test func theDeadlineEndsASlowDownload() async {
    downloader.hangs = { [clock] in clock.expire() }
    #expect(await load() == nil)
    #expect(files.isEmpty)
  }

  @Test func aCancelledLoadLeavesNothing() async {
    let started = AsyncStream<Void>.makeStream()
    downloader.hangs = { started.continuation.yield() }
    let task = Task { await load() }
    for await _ in started.stream { break }
    task.cancel()
    #expect(await task.value == nil)
    #expect(files.isEmpty)
  }

  @Test func aFailedDownloadLeavesNothing() async {
    downloader.failure = URLError(.networkConnectionLost)
    #expect(await load() == nil)
    #expect(files.isEmpty)
  }

  @Test(arguments: [(404, "image/jpeg"), (200, "image/webp"), (200, "text/html")])
  func anAnswerThatIsNotAPictureGivesNone(status: Int, mimeType: String) async {
    downloader.status = status
    downloader.mimeType = mimeType
    #expect(await load() == nil)
    #expect(files.isEmpty)
  }

  @Test(arguments: [true, nil] as [Bool?])
  func nothingIsAskedWithTheAppLockOnOrUnknown(appLockIsOn: Bool?) async {
    #expect(await load(appLockIsOn: appLockIsOn) == nil)
    #expect(downloader.requests == 0)
  }

  @Test func nothingIsAskedWithLessThanEightSecondsLeft() async {
    #expect(await load(budgetLeft: .seconds(7)) == nil)
    #expect(downloader.requests == 0)
  }

  @Test func theTransformedFileIsTheOneKept() async throws {
    downloader.mimeType = "application/octet-stream"
    let file = try #require(
      await load(mimeType: "image/png") { _, output in try Data([9]).write(to: output) })
    #expect(file.pathExtension == "png")
    #expect(try Data(contentsOf: file) == Data([9]))
    #expect(files == [file.lastPathComponent])
  }

  @Test func aFailedTransformLeavesNothing() async {
    #expect(await load(transform: { _, _ in throw CocoaError(.fileReadCorruptFile) }) == nil)
    #expect(files.isEmpty)
  }

  @Test func oldLeftoversAreRemovedAndFreshFilesStay() async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let old = directory.appending(path: "old.part")
    let fresh = directory.appending(path: "fresh.part")
    try Data().write(to: old)
    try Data().write(to: fresh)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -600)],
      ofItemAtPath: old.path(percentEncoded: false))
    #expect(await load(appLockIsOn: true) == nil)
    #expect(files == ["fresh.part"])
  }

  @Test func aFileThatCannotBeAttachedIsRemoved() async throws {
    let file = try #require(await load())
    let attachment: Int? = NotificationPictureLoader<ContinuousClock>.attach(file) { _ in
      throw CocoaError(.fileReadCorruptFile)
    }
    #expect(attachment == nil)
    #expect(files.isEmpty)
  }
}

private final class StubProtocol: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "image/png"])
    else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(count: 8))
    client?.urlProtocol(self, didLoad: Data(count: 8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

struct URLSessionPictureDownloaderTests {
  private let file = FileManager.default.temporaryDirectory.appending(
    path: "picture-369-\(UUID().uuidString)")

  private func isUsable(cap: Int) async throws -> Bool {
    let sink = try PictureSink(file: file, cap: cap)
    let downloader = URLSessionPictureDownloader(protocolClasses: [StubProtocol.self])
    let url = try #require(URL(string: "https://homeserver.example/picture"))
    try? await downloader.download(URLRequest(url: url), into: sink)
    let size = try Data(contentsOf: file).count
    #expect(size <= cap)
    try FileManager.default.removeItem(at: file)
    return sink.close().isUsable
  }

  @Test func theWholeAnswerArrivesUnderTheCap() async throws {
    #expect(try await isUsable(cap: 100))
  }

  @Test func theCapHoldsForARealSession() async throws {
    #expect(try await isUsable(cap: 10) == false)
  }

  @Test func aCompletionThatComesFirstStillEndsTheWait() async throws {
    let sink = try PictureSink(file: file, cap: 1)
    defer { try? FileManager.default.removeItem(at: file) }
    let delegate = PictureTaskDelegate(sink: sink)
    let url = try #require(URL(string: "https://homeserver.example/picture"))
    delegate.urlSession(
      .shared, task: URLSession.shared.dataTask(with: url),
      didCompleteWithError: URLError(.cancelled))
    await #expect(throws: URLError.self) {
      try await withCheckedThrowingContinuation { delegate.wait($0) }
    }
  }

  @Test func onlyTheSameOriginIsFollowed() {
    let home = URL(string: "https://hs.example/a")
    #expect(PictureTaskDelegate.isSameOrigin(home, URL(string: "https://HS.example/b")))
    #expect(!PictureTaskDelegate.isSameOrigin(home, URL(string: "https://cdn.example/a")))
    #expect(!PictureTaskDelegate.isSameOrigin(home, URL(string: "http://hs.example/a")))
    #expect(!PictureTaskDelegate.isSameOrigin(home, URL(string: "https://hs.example:444/a")))
  }
}

struct SharedAppLockTests {
  @Test func theLockIsUnknownUntilTheAppWritesIt() throws {
    let name = "picture-369-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: name) }
    let lock = SharedAppLock(suiteName: name)
    #expect(lock.isEnabled == nil)
    lock.record(true)
    #expect(lock.isEnabled == true)
    lock.record(false)
    #expect(lock.isEnabled == false)
  }
}
