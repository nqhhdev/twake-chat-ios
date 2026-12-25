import AppShared
import Foundation

struct SlidingSyncRediscovery: Sendable {
  static let feature = "org.matrix.simplified_msc3575"
  static let fileName = "sliding-sync.json"

  private struct Answer: Codable {
    let userId: String
    let deviceId: String
    let version: String
  }

  let storeDirectory: URL
  let fetch: @Sendable (URL) async -> Data?

  private var file: URL { storeDirectory.appending(path: Self.fileName) }

  func applied(to stored: StoredSession) -> StoredSession {
    guard let data = try? Data(contentsOf: file),
      let answer = try? JSONDecoder().decode(Answer.self, from: data),
      answer.userId == stored.userId, answer.deviceId == stored.deviceId
    else { return stored }
    return StoredSession(
      userId: stored.userId, deviceId: stored.deviceId, homeserverURL: stored.homeserverURL,
      accessToken: stored.accessToken, refreshToken: stored.refreshToken,
      slidingSyncVersion: answer.version, authenticationIssuer: stored.authenticationIssuer,
      oauthData: stored.oauthData)
  }

  func run(for stored: StoredSession) async {
    let url = stored.homeserverURL.appending(path: "_matrix/client/versions")
    guard let data = await fetch(url), let found = Self.version(in: data) else { return }
    let kept = applied(to: stored).slidingSyncVersion ?? UserSessionMapper.slidingSyncNative
    guard found != kept else { return }
    let answer = Answer(userId: stored.userId, deviceId: stored.deviceId, version: found)
    try? JSONEncoder().encode(answer).write(to: file, options: .atomic)
  }

  static func version(in data: Data) -> String? {
    guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      answer["versions"] is [String]
    else { return nil }
    let features = answer["unstable_features"] as? [String: Any]
    return features?[feature] as? Bool == true
      ? UserSessionMapper.slidingSyncNative : UserSessionMapper.slidingSyncNone
  }

  static func serverVersions(_ url: URL) async -> Data? {
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse)?.statusCode == 200
    else { return nil }
    return data
  }
}
