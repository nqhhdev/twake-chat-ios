import Domain
import Foundation

public actor IdentityServerProxy: IdentityRepository {
  static let lookupBatch = 500

  struct AccountState: Sendable {
    var userId: String?
    var service: IdentityService??
    var token: String?
    var pepper: String?
    var terms = IdentityTerms()
    var matcher: ContactMatcher?

    func forAccount(_ userId: String) -> AccountState {
      self.userId == userId ? self : AccountState(userId: userId)
    }
  }

  private let clientProxy: @Sendable () async -> ClientProxy?
  private let capabilities: any ServerCapabilitiesRepository
  private let transport: IdentityService.Transport
  private let language: String
  private let contactMatches: ContactMatchCache
  private var account = AccountState()

  private var service: IdentityService?? {
    get { account.service }
    set { account.service = newValue }
  }
  private var token: String? {
    get { account.token }
    set { account.token = newValue }
  }
  private var pepper: String? {
    get { account.pepper }
    set { account.pepper = newValue }
  }

  public init(
    authentication: MatrixAuthenticationRepository,
    capabilities: any ServerCapabilitiesRepository,
    contactMatches: ContactMatchCache,
    language: String = Locale.current.language.languageCode?.identifier ?? "en"
  ) {
    clientProxy = { await authentication.clientProxy }
    self.capabilities = capabilities
    self.contactMatches = contactMatches
    transport = { request in
      guard let (data, response) = try? await URLSession.shared.data(for: request),
        let http = response as? HTTPURLResponse
      else { return nil }
      return (http.statusCode, data)
    }
    self.language = language
  }

  public func status() async -> IdentityServerStatus {
    guard let client = await clientProxy(), let service = await service(client) else {
      return .unavailable
    }
    let language = language
    return await account.terms.status(
      server: service.idServer,
      fetch: { () async throws(IdentityError) in try await service.policies(language: language) },
      accepted: { await self.acceptedTerms(client) })
  }

  public func acceptTerms(_ policies: [IdentityPolicy]) async throws(IdentityError) {
    let (client, service) = try await access()
    let urls = policies.map(\.url)
    try await withToken(client, service) { token throws(IdentityError) in
      try await service.accept(urls, token: token)
    }
    let accepted = await acceptedTerms(client) ?? []
    let all = Array(Set(accepted).union(urls.map(\.absoluteString))).sorted()
    if let userId = try? client.userId,
      let request = ClientServerRequest.make(
        client: client.client,
        path: "user/\(ClientServerRequest.encode(userId))/account_data/m.accepted_terms",
        method: "PUT", json: ["accepted": all])
    {
      _ = await ClientServerRequest.answer(request)
    }
    await account.terms.wereAccepted()
  }

  public func lookup(_ addresses: [ContactAddress]) async throws(IdentityError)
    -> [ContactAddress: String]
  {
    guard !addresses.isEmpty else { return [:] }
    let (client, service) = try await access()
    var found: [ContactAddress: String] = [:]
    let unique = Array(Set(addresses))
    for start in stride(from: 0, to: unique.count, by: Self.lookupBatch) {
      let batch = Array(unique[start..<min(start + Self.lookupBatch, unique.count)])
      let mapped = try await withToken(client, service) { token throws(IdentityError) in
        try await self.lookup(batch, service: service, token: token)
      }
      found.merge(mapped) { _, new in new }
    }
    return found
  }

  public func cachedContactMatches(_ request: ContactMatchRequest) async -> ContactMatches {
    guard let client = await clientProxy(), let matcher = matcher(client) else {
      return ContactMatches()
    }
    return await matcher.cached(request)
  }

  public func matchContacts(
    _ request: ContactMatchRequest, onPage: @Sendable (ContactMatches) async -> Void
  ) async throws(IdentityError) -> ContactMatches {
    let (client, service) = try await access()
    guard let matcher = matcher(client) else { throw .notSignedIn }
    let server = ContactMatcher.Server(
      id: service.baseURL.absoluteString,
      pepper: { () async throws(IdentityError) in
        try await self.withToken(client, service) { token throws(IdentityError) in
          try await service.pepper(token: token)
        }
      },
      lookup: { (hashes, pepper) async throws(IdentityError) in
        try await self.withToken(client, service) { token throws(IdentityError) in
          try await service.lookup(hashes: hashes, pepper: pepper, token: token)
        }
      })
    return try await matcher.match(request, server: server, onPage: onPage)
  }

  public func forgetContactMatches() async {
    guard let client = await clientProxy(), let userId = try? client.userId else { return }
    contactMatches.remove(userId)
  }

  public func invite(_ address: ContactAddress, roomId: String) async throws(IdentityError) {
    let (client, service) = try await access()
    try await withToken(client, service) { token throws(IdentityError) in
      guard
        let request = ClientServerRequest.make(
          client: client.client, path: "rooms/\(ClientServerRequest.encode(roomId))/invite",
          method: "POST",
          json: Self.inviteBody(address, idServer: service.idServer, token: token))
      else { throw .notSignedIn }
      try await Self.matrixAnswer(request)
    }
  }

  public func startDirectChat(inviting address: ContactAddress) async throws(IdentityError)
    -> String
  {
    let (client, service) = try await access()
    return try await withToken(client, service) { token throws(IdentityError) in
      guard
        let request = ClientServerRequest.make(
          client: client.client, path: "createRoom", method: "POST",
          json: Self.directChatBody(address, idServer: service.idServer, token: token))
      else { throw .notSignedIn }
      guard let roomId = try await Self.matrixAnswer(request)["room_id"] as? String else {
        throw .requestFailed
      }
      return roomId
    }
  }

  static func inviteBody(_ address: ContactAddress, idServer: String, token: String) -> [String:
    String]
  {
    [
      "id_server": idServer, "id_access_token": token, "medium": address.medium,
      "address": address.matrixAddress,
    ]
  }

  static func directChatBody(_ address: ContactAddress, idServer: String, token: String)
    -> [String: Any]
  {
    [
      "is_direct": true, "preset": "trusted_private_chat", "visibility": "private",
      "invite_3pid": [inviteBody(address, idServer: idServer, token: token)],
      "initial_state": [
        [
          "type": "m.room.encryption", "state_key": "",
          "content": ["algorithm": "m.megolm.v1.aes-sha2"],
        ]
      ],
    ]
  }

  @discardableResult
  private static func matrixAnswer(_ request: URLRequest) async throws(IdentityError) -> [String:
    Any]
  {
    guard let (status, data) = await ClientServerRequest.answer(request) else {
      throw .requestFailed
    }
    guard status == 200 else {
      throw IdentityService.errorCode(data) == "M_UNAUTHORIZED" ? .notSignedIn : .requestFailed
    }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
  }

  private func lookup(_ batch: [ContactAddress], service: IdentityService, token: String)
    async throws(IdentityError) -> [ContactAddress: String]
  {
    for attempt in 0..<2 {
      let pepper = try await currentPepper(service, token: token, refresh: attempt > 0)
      let hashes = batch.map { IdentityService.hash($0, pepper: pepper) }
      switch try await service.lookup(hashes: hashes, pepper: pepper, token: token) {
      case .mappings(let mappings):
        return Dictionary(
          zip(batch, hashes).compactMap { address, hash in mappings[hash].map { (address, $0) } },
          uniquingKeysWith: { first, _ in first })
      case .invalidPepper: continue
      }
    }
    throw .requestFailed
  }

  private func currentPepper(_ service: IdentityService, token: String, refresh: Bool)
    async throws(IdentityError) -> String
  {
    if let pepper, !refresh { return pepper }
    let fresh = try await service.pepper(token: token)
    pepper = fresh
    return fresh
  }

  private func withToken<T: Sendable>(
    _ client: ClientProxy, _ service: IdentityService,
    _ body: (String) async throws(IdentityError) -> T
  ) async throws(IdentityError) -> T {
    do {
      do {
        return try await body(try await currentToken(client, service))
      } catch .notSignedIn {
        token = nil
        return try await body(try await currentToken(client, service))
      }
    } catch .termsNotAccepted {
      await account.terms.forget()
      throw .termsNotAccepted
    }
  }

  private func currentToken(_ client: ClientProxy, _ service: IdentityService)
    async throws(IdentityError) -> String
  {
    if let token { return token }
    guard let userId = try? client.userId,
      let request = ClientServerRequest.make(
        client: client.client,
        path: "user/\(ClientServerRequest.encode(userId))/openid/request_token", method: "POST",
        json: [:]),
      let (status, openID) = await ClientServerRequest.answer(request), status == 200
    else { throw .requestFailed }
    let fresh = try await service.register(openID: openID)
    token = fresh
    let accepted = Set(await acceptedTerms(client) ?? [])
    let language = language
    if let policies = try? await account.terms.policies({ () async throws(IdentityError) in
      try await service.policies(language: language)
    }) {
      let known = policies.map(\.url).filter { accepted.contains($0.absoluteString) }
      if !known.isEmpty { try? await service.accept(known, token: fresh) }
    }
    return fresh
  }

  private func access() async throws(IdentityError) -> (ClientProxy, IdentityService) {
    guard let client = await clientProxy() else { throw .notSignedIn }
    guard let service = await service(client) else { throw .unavailable }
    return (client, service)
  }

  private func matcher(_ client: ClientProxy) -> ContactMatcher? {
    guard let userId = try? client.userId else { return nil }
    account = account.forAccount(userId)
    if let matcher = account.matcher { return matcher }
    let matcher = ContactMatcher(userId: userId, cache: contactMatches)
    account.matcher = matcher
    return matcher
  }

  private func service(_ client: ClientProxy) async -> IdentityService? {
    guard let userId = try? client.userId else { return nil }
    account = account.forAccount(userId)
    if let service { return service }
    let found = await discover(client).flatMap {
      IdentityService(baseURL: $0, transport: transport)
    }
    service = .some(found)
    return found
  }

  private func discover(_ client: ClientProxy) async -> URL? {
    guard let userId = try? client.userId else { return nil }
    var accountData: Data?
    if let request = ClientServerRequest.make(
      client: client.client,
      path: "user/\(ClientServerRequest.encode(userId))/account_data/m.identity_server"),
      let (status, data) = await ClientServerRequest.answer(request), status == 200
    {
      accountData = data
    }
    if let accountData, case .some(.none) = IdentityService.baseURL(fromAccountData: accountData) {
      contactMatches.remove(userId)
    }
    return Self.server(accountData: accountData, capabilities: await capabilities.current())
  }

  static func server(accountData: Data?, capabilities: ServerCapabilities) -> URL? {
    if let accountData, let chosen = IdentityService.baseURL(fromAccountData: accountData) {
      return chosen
    }
    return capabilities.identityServer
  }

  static func acceptedTerms(from answer: (Int, Data)?) -> [String]? {
    guard let (status, data) = answer else { return nil }
    if status == 404 { return [] }
    guard status == 200,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return object["accepted"] as? [String] ?? []
  }

  private func acceptedTerms(_ client: ClientProxy) async -> [String]? {
    guard let userId = try? client.userId,
      let request = ClientServerRequest.make(
        client: client.client,
        path: "user/\(ClientServerRequest.encode(userId))/account_data/m.accepted_terms")
    else { return nil }
    return Self.acceptedTerms(from: await ClientServerRequest.answer(request))
  }
}
