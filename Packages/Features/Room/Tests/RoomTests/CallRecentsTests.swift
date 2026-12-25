import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct CallRecentsTests {
  private let provider = FakeCallProvider()
  private let suite = "CallRecentsTests-\(UUID().uuidString)"

  private func reporter() throws -> CallKitReporter {
    let defaults = try #require(UserDefaults(suiteName: suite))
    return CallKitReporter(
      provider: provider, audio: .fake(), clock: TestClock(), defaults: defaults)
  }

  private func cleanUp() {
    UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
  }

  private var applied: [Bool] {
    provider.actions.compactMap {
      if case .listsCallsInRecents(let lists) = $0 { lists } else { nil }
    }
  }

  private func ring(account: String? = "@alice:a") -> CallRing {
    CallRing(
      roomId: "!room:a", eventId: "$ring", roomName: "Team", isVoice: false,
      expiresAt: Date().addingTimeInterval(60), accountUserId: account)
  }

  @Test func callsAreListedUntilThePersonTurnsItOff() throws {
    defer { cleanUp() }
    let first = try reporter()
    #expect(first.listsCallsInRecents)
    #expect(applied.isEmpty)

    first.listsCallsInRecents = false
    #expect(applied == [false])

    let second = try reporter()
    #expect(!second.listsCallsInRecents)
    #expect(applied == [false, false])
  }

  @Test func aChangeDuringACallWaitsForItsEnd() async throws {
    defer { cleanUp() }
    let reporter = try reporter()
    let id = UUID()
    await reporter.reportStarted(id, roomId: "!room:a", title: "Team", hasVideo: true)

    reporter.listsCallsInRecents = false
    #expect(applied.isEmpty)

    await reporter.reportEnded(id)
    #expect(applied == [false])
  }

  @Test(arguments: [true, false])
  func aChangeDuringARingWaitsForItsEnd(isDeclined: Bool) async throws {
    defer { cleanUp() }
    let reporter = try reporter()
    _ = await reporter.reportIncoming(ring())

    reporter.listsCallsInRecents = false
    #expect(applied.isEmpty)

    if isDeclined {
      provider.end(try #require(provider.incomingIds.first))
    } else {
      reporter.endIncoming(eventId: "$ring", as: .remoteEnded)
    }
    #expect(applied == [false])
  }

  @Test func answeringARingDoesNotApplyTheChangeYet() async throws {
    defer { cleanUp() }
    let reporter = try reporter()
    _ = await reporter.reportIncoming(ring())
    reporter.listsCallsInRecents = false

    provider.answer(try #require(provider.incomingIds.first))

    #expect(applied.isEmpty)
  }

  @Test func anOutgoingCallIsNamedByAccountAndRoomAndShownByRoomName() async throws {
    defer { cleanUp() }
    let reporter = try reporter()
    reporter.accountUserId = { "@alice:a" }
    var started: [String] = []
    reporter.onStarted = { roomId, title, hasVideo in
      started.append("\(roomId) \(title) \(hasVideo)")
    }
    let id = UUID()

    await reporter.reportStarted(id, roomId: "!room:a", title: "Team", hasVideo: false)

    let update = CallProviderUpdate(
      handle: "twake:@alice:a/!room:a", title: "Team", hasVideo: false)
    #expect(provider.actions.contains(.start(id, update)))
    #expect(started == ["!room:a Team false"])
  }

  @Test func aRingIsNamedByTheAccountItIsFor() async throws {
    defer { cleanUp() }
    let reporter = try reporter()
    reporter.accountUserId = { "@alice:a" }

    _ = await reporter.reportIncoming(ring(account: "@bob:b"))

    let id = try #require(provider.incomingIds.first)
    let update = CallProviderUpdate(handle: "twake:@bob:b/!room:a", title: "Team", hasVideo: true)
    #expect(provider.actions.contains(.incoming(id, update)))
  }
}
