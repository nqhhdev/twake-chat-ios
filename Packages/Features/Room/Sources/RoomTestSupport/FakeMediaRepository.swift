import Domain
import Foundation

/// A hand-written `MediaRepository` for tests (ADR 0010): answers every call with `result` and records the files
/// asked for.
public final class FakeMediaRepository: MediaRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _result: Result<Data, MediaError> = .success(Data())
  private var _fileNames: [String] = []
  private var _downloaded: [URL] = []
  private var inFlight = 0
  private var _maxInFlight = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var _sources: [String] = []

  public let outgoingDirectory = OutgoingFiles.directory(for: "test-\(UUID().uuidString)")

  public init() {}

  public var result: Result<Data, MediaError> {
    get { lock.withLock { _result } }
    set { lock.withLock { _result = newValue } }
  }

  public var fileNames: [String] { lock.withLock { _fileNames } }

  public var downloaded: [URL] { lock.withLock { _downloaded } }

  public var requestedSources: [String] { lock.withLock { _sources } }

  public var pairsDownloads = false

  public var uploadLimit: Int?

  public func maxUploadSize() async -> Int? { uploadLimit }

  private var _onDevice: Set<String> = []

  public func keepOnDevice(_ source: String) {
    lock.withLock { _ = _onDevice.insert(source) }
  }

  public func hasFile(_ media: MediaReference) async -> Bool {
    lock.withLock { _onDevice.contains(media.source) }
  }

  public var maxInFlight: Int { lock.withLock { _maxInFlight } }

  public func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError)
    -> Data
  {
    lock.withLock { _sources.append(media.source) }
    return try result.get()
  }

  public func content(_ media: MediaReference) async throws(MediaError) -> Data {
    lock.withLock { _sources.append(media.source) }
    return try result.get()
  }

  public func file(_ media: MediaReference, filename: String) async throws(MediaError)
    -> DownloadedMedia
  {
    let waits = lock.withLock { () -> Bool in
      inFlight += 1
      _maxInFlight = max(_maxInFlight, inFlight)
      _fileNames.append(filename)
      _sources.append(media.source)
      return pairsDownloads
    }
    if waits { await pair() }
    lock.withLock { inFlight -= 1 }
    _ = try result.get()
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "decrypted-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: filename)
    try? Data("decrypted".utf8).write(to: url)
    lock.withLock { _downloaded.append(url) }
    return DownloadedMedia(url: url, cleanup: folder)
  }

  private func pair() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready: [CheckedContinuation<Void, Never>] = lock.withLock {
        waiting.append(continuation)
        guard waiting.count >= 2 else { return [] }
        let ready = waiting
        waiting = []
        return ready
      }
      for waiter in ready { waiter.resume() }
    }
  }
}
