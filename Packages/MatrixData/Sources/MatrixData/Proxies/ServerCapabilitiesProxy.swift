import Domain
import Foundation

public actor ServerCapabilitiesProxy: ServerCapabilitiesRepository {
  struct Account: Sendable {
    let userId: String
    let homeserver: URL?
  }

  private let account: @Sendable () async -> Account?
  private let session: URLSession
  private let build: BuildServices
  private var cached: (userId: String, capabilities: ServerCapabilities)?
  private var loading: (userId: String, task: Task<ServerCapabilities, Never>)?

  public init(authentication: MatrixAuthenticationRepository, build: BuildServices) {
    self.init(
      account: {
        guard let client = await authentication.clientProxy, let userId = try? client.userId
        else { return nil }
        let homeserver = (try? client.client.session().homeserverUrl).flatMap(URL.init(string:))
        return Account(userId: userId, homeserver: homeserver)
      }, session: .shared, build: build)
  }

  init(
    account: @escaping @Sendable () async -> Account?, session: URLSession, build: BuildServices
  ) {
    self.account = account
    self.session = session
    self.build = build
  }

  public func current() async -> ServerCapabilities {
    guard let account = await account() else { return ServerCapabilities(build: build) }
    if let cached, cached.userId == account.userId { return cached.capabilities }
    return await load(account)
  }

  public func known() async -> ServerCapabilities? {
    guard let account = await account() else { return nil }
    _ = await current()
    return cached?.userId == account.userId ? cached?.capabilities : nil
  }

  @discardableResult public func refresh() async -> ServerCapabilities {
    guard let account = await account() else { return ServerCapabilities(build: build) }
    if let loading, loading.userId == account.userId { return await loading.task.value }
    return await load(account)
  }

  private func load(_ account: Account) async -> ServerCapabilities {
    if let loading, loading.userId == account.userId { return await loading.task.value }
    let task = Task { [session, build] in
      await Self.fetch(account, session: session, build: build)
    }
    loading = (account.userId, Task { await task.value.capabilities })
    let fetched = await task.value
    if loading?.userId == account.userId { loading = nil }
    if fetched.isDefinitive { cached = (account.userId, fetched.capabilities) }
    return fetched.capabilities
  }

  private struct Fetched: Sendable {
    let capabilities: ServerCapabilities
    let isDefinitive: Bool
  }

  private struct Answer {
    let data: Data?
    let isDefinitive: Bool
  }

  private static func fetch(_ account: Account, session: URLSession, build: BuildServices) async
    -> Fetched
  {
    let serverName = ServerCapabilitiesParser.serverName(ofUserId: account.userId) ?? ""
    let wellKnown = await answer(
      of: URL(string: "https://\(serverName)/.well-known/matrix/client"), session: session)
    let versions = await answer(
      of: account.homeserver?.appending(path: "_matrix/client/versions"), session: session)
    return Fetched(
      capabilities: ServerCapabilitiesParser.capabilities(
        wellKnown: wellKnown.data, versions: versions.data, serverName: serverName,
        homeserver: account.homeserver, build: build),
      isDefinitive: wellKnown.isDefinitive)
  }

  private static func answer(of url: URL?, session: URLSession) async -> Answer {
    guard let url, url.host() != nil else { return Answer(data: nil, isDefinitive: true) }
    guard case (let data, let response)? = try? await session.data(from: url),
      let status = (response as? HTTPURLResponse)?.statusCode
    else { return Answer(data: nil, isDefinitive: false) }
    if status == 404 { return Answer(data: nil, isDefinitive: true) }
    guard status == 200, (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    else { return Answer(data: nil, isDefinitive: false) }
    return Answer(data: data, isDefinitive: true)
  }
}
