import Domain
import Foundation
import os

struct MediaUpload: Sendable {
  struct Account: Sendable {
    let homeserver: String
    let accessToken: String
  }

  typealias Transport =
    @Sendable (URLRequest, URL, any URLSessionTaskDelegate) async throws -> (Data, URLResponse)

  static let attempts = 3
  static let longestPause = 30.0
  static let answerTimeout = 300.0

  let account: @Sendable () throws -> Account
  let renew: @Sendable () async -> Void
  var gate = UploadGate()
  var transport: Transport = MediaUpload.transport(over: .shared)
  var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

  static func transport(over session: URLSession) -> Transport {
    { request, file, delegate in
      try await session.upload(for: request, fromFile: file, delegate: delegate)
    }
  }

  func upload(_ file: URL, mimeType: String, progress: UploadProgress?) async throws -> String {
    try await gate.run {
      try await send(file, mimeType: mimeType, progress: progress)
    }
  }

  private func send(_ file: URL, mimeType: String, progress: UploadProgress?) async throws -> String
  {
    var isRenewed = false
    var attempt = 1
    while true {
      try Task.checkCancellation()
      let request = try Self.request(account(), mimeType: mimeType)
      let observer = UploadObserver(report: progress)
      let data: Data
      let response: HTTPURLResponse?
      do {
        let (body, answer) = try await transport(request, file, observer)
        data = body
        response = answer as? HTTPURLResponse
      } catch {
        try Task.checkCancellation()
        guard !observer.isBodySent, attempt < Self.attempts else {
          throw TimelineError.requestFailed
        }
        try await pause(.seconds(attempt))
        attempt += 1
        continue
      }
      switch response?.statusCode ?? 0 {
      case 200:
        guard let uri = Self.object(data)["content_uri"] as? String, uri.hasPrefix("mxc://")
        else { throw TimelineError.uploadFailed }
        return uri
      case 401 where !isRenewed:
        isRenewed = true
        await renew()
      case let status
      where status == 429 || status == 503
        || ((status == 502 || status == 504) && !observer.isBodySent):
        let asked = Self.asked(data, response)
        guard attempt < Self.attempts, (asked ?? 0) <= Self.longestPause else {
          throw TimelineError.requestFailed
        }
        try await pause(.seconds(asked ?? Double(attempt)))
        attempt += 1
      case 403: throw TimelineError.forbidden
      case 413: throw TimelineError.tooLarge
      default: throw TimelineError.requestFailed
      }
    }
  }

  private static func request(_ account: Account, mimeType: String) throws -> URLRequest {
    var root = account.homeserver
    if root.hasSuffix("/") { root.removeLast() }
    guard let url = URL(string: root + "/_matrix/media/v3/upload") else {
      throw TimelineError.requestFailed
    }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = answerTimeout
    request.setValue("Bearer \(account.accessToken)", forHTTPHeaderField: "Authorization")
    request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
    return request
  }

  private static func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
  }

  private static func asked(_ data: Data, _ response: HTTPURLResponse?) -> Double? {
    let body = (object(data)["retry_after_ms"] as? NSNumber).map { $0.doubleValue / 1000 }
    let header = response?.value(forHTTPHeaderField: "Retry-After").flatMap(seconds)
    return [body, header].compactMap(\.self).max().map { max($0, 0) }
  }

  private static func seconds(_ retryAfter: String) -> Double? {
    if let seconds = Double(retryAfter) { return seconds }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return format.date(from: retryAfter)?.timeIntervalSinceNow
  }
}

private final class UploadObserver: NSObject, URLSessionTaskDelegate {
  private let report: UploadProgress?
  private let sent = OSAllocatedUnfairLock(initialState: false)

  var isBodySent: Bool { sent.withLock { $0 } }

  init(report: UploadProgress?) {
    self.report = report
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
    totalBytesSent: Int64, totalBytesExpectedToSend: Int64
  ) {
    guard totalBytesExpectedToSend > 0 else { return }
    if totalBytesSent >= totalBytesExpectedToSend { sent.withLock { $0 = true } }
    report?(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
