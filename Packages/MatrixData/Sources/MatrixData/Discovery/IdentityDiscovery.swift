import Foundation

actor IdentityDiscovery {
  enum Choice: Sendable, Equatable {
    case server(URL)
    case declined
    case nothing
    case unreadable
  }

  private var kept: Choice?

  func choose(
    accountData: @Sendable () async -> (Int, Data)?, announced: @Sendable () async -> URL?
  ) async -> Choice {
    if let kept { return kept }
    let choice = await Self.choice(accountData: await accountData(), announced: announced)
    switch choice {
    case .server, .declined: kept = choice
    case .nothing, .unreadable: break
    }
    return choice
  }

  private static func choice(
    accountData: (Int, Data)?, announced: @Sendable () async -> URL?
  ) async -> Choice {
    guard let (status, data) = accountData, status == 200 || status == 404 else {
      return .unreadable
    }
    if status == 200 {
      guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return .unreadable
      }
      if let base = object["base_url"] {
        return (base as? String).flatMap(URL.init(string:)).map(Choice.server) ?? .declined
      }
    }
    return await announced().map(Choice.server) ?? .nothing
  }
}
