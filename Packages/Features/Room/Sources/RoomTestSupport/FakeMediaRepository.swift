import Domain
import Foundation

/// A hand-written `MediaRepository` for tests (ADR 0010): answers every call with `result` and records the files
/// asked for.
public final class FakeMediaRepository: MediaRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var _result: Result<Data, MediaError> = .success(Data())
  private var _fileNames: [String] = []
  private var inFlight = 0
  private var _maxInFlight = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []

  public init() {}

  public var result: Result<Data, MediaError> {
    get { lock.withLock { _result } }
    set { lock.withLock { _result = newValue } }
  }

  public var fileNames: [String] { lock.withLock { _fileNames } }

  /// When set, each download waits until another one is in flight, so a test can see the overlap.
  public var pairsDownloads = false

  public var maxInFlight: Int { lock.withLock { _maxInFlight } }

  public func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError)
    -> Data
  {
    try result.get()
  }

  public func content(_ media: MediaReference) async throws(MediaError) -> Data {
    try result.get()
  }

  public func file(_ media: MediaReference, filename: String) async throws(MediaError)
    -> DownloadedMedia
  {
    let waits = lock.withLock { () -> Bool in
      inFlight += 1
      _maxInFlight = max(_maxInFlight, inFlight)
      _fileNames.append(filename)
      return pairsDownloads
    }
    if waits { await pair() }
    lock.withLock { inFlight -= 1 }
    _ = try result.get()
    return DownloadedMedia(
      url: FileManager.default.temporaryDirectory.appending(path: filename))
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
      ready.forEach { $0.resume() }
    }
  }
}
