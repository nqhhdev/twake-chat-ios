import Foundation

public struct SharedAppLock: Sendable {
  static let key = "appLock.isEnabled"

  private let suiteName: String

  public init(suiteName: String) {
    self.suiteName = suiteName
  }

  public static func inAppGroup() -> SharedAppLock {
    SharedAppLock(suiteName: AppGroupContainer.defaultGroupIdentifier)
  }

  private var defaults: UserDefaults? { SharedDefaults.open(suiteName) }

  public var isEnabled: Bool? { defaults?.object(forKey: Self.key) as? Bool }

  public func record(_ enabled: Bool) {
    defaults?.set(enabled, forKey: Self.key)
  }
}

public protocol PictureDownloading: Sendable {
  func download(_ request: URLRequest, into sink: PictureSink) async throws
}

public final class PictureSink: @unchecked Sendable {
  private let lock = NSLock()
  private let handle: FileHandle
  private let cap: Int
  private var written = 0
  private var accepted = false
  private var refused = false
  private var type: String?

  init(file: URL, cap: Int) throws {
    guard
      FileManager.default.createFile(
        atPath: file.path(percentEncoded: false), contents: nil,
        attributes: NotificationPictureLoader<ContinuousClock>.protection)
    else { throw CocoaError(.fileWriteUnknown) }
    handle = try FileHandle(forWritingTo: file)
    self.cap = cap
  }

  public func begin(status: Int, mimeType: String?, expectedLength: Int64) -> Bool {
    lock.withLock {
      guard !refused, status == 200, expectedLength <= Int64(cap) else {
        refused = true
        return false
      }
      accepted = true
      type = mimeType
      return true
    }
  }

  public func write(_ data: Data) -> Bool {
    lock.withLock {
      guard accepted, !refused, data.count <= cap - written,
        (try? handle.write(contentsOf: data)) != nil
      else {
        refused = true
        return false
      }
      written += data.count
      return true
    }
  }

  func close() -> (isUsable: Bool, mimeType: String?) {
    lock.withLock {
      let isUsable = accepted && !refused && written > 0
      refused = true
      try? handle.close()
      return (isUsable, type)
    }
  }
}

public struct NotificationPictureLoader<C: Clock>: Sendable where C.Duration == Duration {
  public static var byteCap: Int { 2 * 1024 * 1024 }
  public static var deadline: Duration { .seconds(5) }
  public static var extensionBudget: Duration { .seconds(30) }
  public static var minimumBudget: Duration { .seconds(8) }
  static var leftoverAge: TimeInterval { 60 }

  static var protection: [FileAttributeKey: Any] {
    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
  }

  public static var directory: URL {
    FileManager.default.temporaryDirectory.appending(
      path: "notification-pictures", directoryHint: .isDirectory)
  }

  private let downloader: any PictureDownloading
  private let clock: C
  private let directory: URL
  private let byteCap: Int

  public init(
    downloader: any PictureDownloading, clock: C, directory: URL = Self.directory,
    byteCap: Int = Self.byteCap
  ) {
    self.downloader = downloader
    self.clock = clock
    self.directory = directory
    self.byteCap = byteCap
  }

  public func load(
    _ request: URLRequest, mimeType: String? = nil, appLockIsOn: Bool?, budgetLeft: Duration,
    transform: (@Sendable (URL, URL) throws -> Void)? = nil
  ) async -> URL? {
    removeLeftovers(now: Date())
    guard appLockIsOn == false, budgetLeft >= Self.minimumBudget else { return nil }
    let name = UUID().uuidString
    let part = directory.appending(path: name + ".part", directoryHint: .notDirectory)
    let plain = directory.appending(path: name + ".plain", directoryHint: .notDirectory)
    defer {
      try? FileManager.default.removeItem(at: part)
      try? FileManager.default.removeItem(at: plain)
    }
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: Self.protection)
      let sink = try PictureSink(file: part, cap: byteCap)
      let finished = await download(request, into: sink)
      let answer = sink.close()
      guard finished, answer.isUsable, !Task.isCancelled,
        let fileExtension = Self.fileExtension(for: mimeType ?? answer.mimeType)
      else { return nil }
      var ready = part
      if let transform {
        guard
          FileManager.default.createFile(
            atPath: plain.path(percentEncoded: false), contents: nil, attributes: Self.protection)
        else { return nil }
        try transform(part, plain)
        ready = plain
      }
      let file = directory.appending(
        path: name + "." + fileExtension, directoryHint: .notDirectory)
      try FileManager.default.moveItem(at: ready, to: file)
      return file
    } catch {
      return nil
    }
  }

  public static func attach<Attachment>(
    _ file: URL, _ make: (URL) throws -> Attachment
  ) -> Attachment? {
    do {
      return try make(file)
    } catch {
      try? FileManager.default.removeItem(at: file)
      return nil
    }
  }

  private func download(_ request: URLRequest, into sink: PictureSink) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask { [downloader] in
        (try? await downloader.download(request, into: sink)) != nil
      }
      group.addTask { [clock] in
        try? await clock.sleep(for: Self.deadline)
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }

  private func removeLeftovers(now: Date) {
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for file in files {
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      if now.timeIntervalSince(modified ?? .distantPast) > Self.leftoverAge {
        try? FileManager.default.removeItem(at: file)
      }
    }
  }

  private static func fileExtension(for mimeType: String?) -> String? {
    switch mimeType?.lowercased() {
    case "image/jpeg", "image/jpg": "jpg"
    case "image/png": "png"
    case "image/gif": "gif"
    default: nil
    }
  }
}

public struct URLSessionPictureDownloader: PictureDownloading {
  private let protocolClasses: [AnyClass]

  public init() {
    protocolClasses = []
  }

  init(protocolClasses: [AnyClass]) {
    self.protocolClasses = protocolClasses
  }

  public func download(_ request: URLRequest, into sink: PictureSink) async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    if !protocolClasses.isEmpty { configuration.protocolClasses = protocolClasses }
    let delegate = PictureTaskDelegate(sink: sink)
    let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let task = session.dataTask(with: request)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        delegate.wait(continuation)
        task.resume()
      }
    } onCancel: {
      task.cancel()
    }
  }
}

final class PictureTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private let sink: PictureSink
  private var continuation: CheckedContinuation<Void, any Error>?
  private var outcome: Result<Void, any Error>?

  init(sink: PictureSink) {
    self.sink = sink
  }

  func wait(_ continuation: CheckedContinuation<Void, any Error>) {
    let outcome = lock.withLock {
      if self.outcome == nil { self.continuation = continuation }
      return self.outcome
    }
    if let outcome { continuation.resume(with: outcome) }
  }

  static func isSameOrigin(_ first: URL?, _ second: URL?) -> Bool {
    guard let first, let second else { return false }
    return first.scheme?.lowercased() == second.scheme?.lowercased()
      && first.host()?.lowercased() == second.host()?.lowercased() && first.port == second.port
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    let same = Self.isSameOrigin(task.originalRequest?.url, request.url)
    completionHandler(same ? request : nil)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    let accepted = sink.begin(
      status: (response as? HTTPURLResponse)?.statusCode ?? 0, mimeType: response.mimeType,
      expectedLength: response.expectedContentLength)
    completionHandler(accepted ? .allow : .cancel)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    if !sink.write(data) { dataTask.cancel() }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    let outcome: Result<Void, any Error> = error.map { .failure($0) } ?? .success(())
    let waiting = lock.withLock {
      self.outcome = outcome
      defer { continuation = nil }
      return continuation
    }
    waiting?.resume(with: outcome)
  }
}
