import Domain
import Foundation

struct MediaUpload: Sendable {
  struct Account: Sendable {
    let homeserver: String
    let accessToken: String
  }

  typealias Transport =
    @Sendable (URLRequest, URL, any URLSessionTaskDelegate) async throws -> (Data, URLResponse)

  static let attempts = 3
  static let longestPause = 30.0

  let account: @Sendable () throws -> Account
  let renew: @Sendable () async -> Void
  var transport: Transport = { request, file, delegate in
    try await URLSession.shared.upload(for: request, fromFile: file, delegate: delegate)
  }
  var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

  func upload(_ file: URL, mimeType: String, progress: UploadProgress?) async throws -> String {
    var isRenewed = false
    var attempt = 1
    while true {
      try Task.checkCancellation()
      let request = try Self.request(account(), mimeType: mimeType)
      let data: Data
      let status: Int
      do {
        let (body, response) = try await transport(request, file, UploadObserver(report: progress))
        data = body
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
      } catch {
        try Task.checkCancellation()
        guard attempt < Self.attempts else { throw TimelineError.requestFailed }
        try await pause(.seconds(attempt))
        attempt += 1
        continue
      }
      switch status {
      case 200:
        guard let uri = Self.object(data)["content_uri"] as? String, uri.hasPrefix("mxc://")
        else { throw TimelineError.uploadFailed }
        return uri
      case 401 where !isRenewed:
        isRenewed = true
        await renew()
      case 429, 502, 503, 504:
        guard attempt < Self.attempts else { throw TimelineError.requestFailed }
        try await pause(Self.wait(data, attempt: attempt))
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
    request.setValue("Bearer \(account.accessToken)", forHTTPHeaderField: "Authorization")
    request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
    return request
  }

  private static func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
  }

  private static func wait(_ data: Data, attempt: Int) -> Duration {
    let asked = (object(data)["retry_after_ms"] as? NSNumber).map { $0.doubleValue / 1000 }
    return .seconds(min(max(asked ?? Double(attempt), 0), longestPause))
  }
}

private final class UploadObserver: NSObject, URLSessionTaskDelegate {
  private let report: UploadProgress?

  init(report: UploadProgress?) {
    self.report = report
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
    totalBytesSent: Int64, totalBytesExpectedToSend: Int64
  ) {
    guard totalBytesExpectedToSend > 0 else { return }
    report?(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
  }
}
