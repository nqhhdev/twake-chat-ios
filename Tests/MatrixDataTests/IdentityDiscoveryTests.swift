import Foundation
import Testing

@testable import MatrixData

private final class IdentityRequests: @unchecked Sendable {
  private let lock = NSLock()
  private var _hosts: [String] = []
  var hosts: [String] { lock.withLock { _hosts } }

  func ask(_ choice: IdentityDiscovery.Choice) async {
    guard case .server(let url) = choice else { return }
    let transport: IdentityService.Transport = { request in
      self.lock.withLock { self._hosts.append(request.url?.host() ?? "") }
      return (200, Data("{}".utf8))
    }
    _ = try? await IdentityService(baseURL: url, transport: transport)?.policies(language: "en")
  }
}

struct IdentityDiscoveryTests {
  private let announced = URL(string: "https://tom.example.org")!
  private let declined = (200, Data(#"{"base_url":null}"#.utf8))

  private func choose(
    _ discovery: IdentityDiscovery, _ answer: (Int, Data)?, announced: URL?
  ) async -> IdentityDiscovery.Choice {
    await discovery.choose(accountData: { answer }, announced: { announced })
  }

  @Test(arguments: [nil, 500, 401, 429])
  func aChoiceThatCannotBeReadReachesNoIdentityServer(status: Int?) async {
    let discovery = IdentityDiscovery()
    let requests = IdentityRequests()
    let failed = status.map { ($0, Data()) }
    await requests.ask(await choose(discovery, failed, announced: announced))
    #expect(requests.hosts.isEmpty)
    await requests.ask(await choose(discovery, declined, announced: announced))
    #expect(requests.hosts.isEmpty)
    #expect(await choose(discovery, nil, announced: announced) == .declined)
  }

  @Test func anUnreadableAccountDataAnswerIsNotAChoice() async {
    let choice = await choose(IdentityDiscovery(), (200, Data("oops".utf8)), announced: announced)
    #expect(choice == .unreadable)
  }

  @Test(arguments: [(404, ""), (200, "{}")])
  func nothingChosenUsesTheAnnouncedServer(status: Int, body: String) async {
    let requests = IdentityRequests()
    let choice = await choose(
      IdentityDiscovery(), (status, Data(body.utf8)), announced: announced)
    await requests.ask(choice)
    #expect(requests.hosts == ["tom.example.org"])
  }

  @Test func theAccountsOwnServerWinsAndIsKept() async {
    let discovery = IdentityDiscovery()
    let own = URL(string: "https://vector.im")!
    let answer = (200, Data(#"{"base_url":"https://vector.im"}"#.utf8))
    #expect(await choose(discovery, answer, announced: announced) == .server(own))
    #expect(await choose(discovery, nil, announced: announced) == .server(own))
  }

  @Test func aFirstVisitOfflineLeavesTheNextOneToReadIt() async {
    let discovery = IdentityDiscovery()
    #expect(await choose(discovery, nil, announced: nil) == .unreadable)
    #expect(await choose(discovery, (404, Data()), announced: announced) == .server(announced))
  }

  @Test func nothingFoundWhileTheServerIsUnknownIsNotKept() async {
    let discovery = IdentityDiscovery()
    #expect(await choose(discovery, (404, Data()), announced: nil) == .nothing)
    #expect(await choose(discovery, (404, Data()), announced: announced) == .server(announced))
  }
}
