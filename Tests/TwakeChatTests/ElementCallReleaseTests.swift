import AppShared
import Domain
import DomainTestSupport
import Foundation
import Testing
import os

@testable import MatrixData

private struct IdleAssertions: BackgroundAssertions {
  @MainActor func begin(_ name: String) -> @MainActor @Sendable () -> Void { {} }
}

@Suite(.serialized)
struct ElementCallReleaseTests {
  private static let roomId = "!call:example.org"
  private static let me = "@alice:example.org"

  private let sessionStore: KeychainSessionStore
  private let storeDirectory: URL

  init() throws {
    let group = try #require(
      Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String)
    sessionStore = KeychainSessionStore(
      service: "app.twake.ios.chat.tests.element-call-release", accessGroup: group,
      items: InMemoryKeychainItems())
    try sessionStore.delete()
    storeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "ElementCallReleaseTests-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func cleanUp() {
    try? sessionStore.delete()
    try? FileManager.default.removeItem(at: storeDirectory)
  }

  private var sync: String {
    """
    {"pos":"1","lists":{"all_rooms":{"count":1}},"extensions":{},"rooms":{"\(Self.roomId)":{\
    "initial":true,"joined_count":1,"invited_count":0,"required_state":[\
    {"type":"m.room.create","state_key":"","sender":"\(Self.me)","event_id":"$create",\
    "origin_server_ts":1,"content":{"room_version":"10"}},\
    {"type":"m.room.member","state_key":"\(Self.me)","sender":"\(Self.me)",\
    "event_id":"$join","origin_server_ts":1,"content":{"membership":"join"}}],\
    "timeline":[]}}}
    """
  }

  @Test(arguments: 1...5)
  func endingACallStopsItsWidgetDriver(run: Int) async throws {
    let timing = StepTimer("widget run \(run)")
    defer { timing.end() }
    let beating = OSAllocatedUnfairLock(initialState: true)
    let thread = Thread {
      while beating.withLock({ $0 }) {
        timing.beat("thread")
        Thread.sleep(forTimeInterval: 10)
      }
    }
    thread.start()
    let task = Task.detached {
      while !Task.isCancelled {
        timing.beat("task")
        try? await Task.sleep(for: .seconds(10))
      }
    }
    defer {
      beating.withLock { $0 = false }
      task.cancel()
    }
    defer { cleanUp() }
    let notFound = (
      status: "404 Not Found", body: #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
    )
    let server = try FakeHomeserver(responses: [
      "/sync": (status: "200 OK", body: sync),
      "/state/m.room.encryption": notFound,
      "/state/m.room.encryption/": notFound,
    ])
    defer { server.stop() }
    timing.mark("fakeHomeserver")
    try sessionStore.save(
      StoredSession(
        userId: Self.me, deviceId: "DEVICE", homeserverURL: server.url,
        accessToken: "access-token", refreshToken: nil, slidingSyncVersion: "native"))
    let repository = MatrixAuthenticationRepository(
      storeDirectory: storeDirectory, sessionStore: sessionStore, lockHolderName: "tests")
    _ = try #require(try await repository.restoreSession())
    timing.mark("restoreSession")
    let client = try #require(await repository.clientProxy)
    timing.mark("clientProxy")
    _ = try await client.room(id: Self.roomId)
    timing.mark("room")
    let calls = ElementCallProxy(
      authentication: repository, fallbackURL: nil, clientId: "tests",
      background: IdleAssertions())
    let session = try await calls.session(
      roomId: Self.roomId, intent: .join, client: client,
      base: try #require(URL(string: "https://call.example.org")))
    timing.mark("session")
    let messages = await session.messagesToWidget()
    timing.mark("messagesToWidget")
    let reading = Task { for await _ in messages {} }
    await waitUntil { session.isAwaitingMessage }
    timing.mark("awaitingMessage")

    await session.end()
    timing.mark("sessionEnd")

    let stopped = await waitForValue(within: .seconds(60)) { () -> Bool in
      await session.running.value
      timing.mark("driverStopped")
      await reading.value
      timing.mark("readingStopped")
      return true
    }
    #expect(stopped == true, "\(server.requests)")
    timing.mark("stopped")
    try? await repository.logout()
    timing.mark("logout")
  }
}
