import Foundation
import Testing

@testable import AppShared

private final class Recorder: @unchecked Sendable {
  private let lock = NSLock()
  private var time: TimeInterval = 1_000
  private var count = 0

  var now: Date { lock.withLock { Date(timeIntervalSince1970: time) } }
  var reloads: Int { lock.withLock { count } }

  func advance(by seconds: TimeInterval) { lock.withLock { time += seconds } }
  func reload() { lock.withLock { count += 1 } }
}

private struct Fixture {
  let name = "widget-283-\(UUID().uuidString)"
  let recorder = Recorder()
  let badges: AccountBadges

  init() throws {
    badges = try #require(AccountBadges(suiteName: name))
  }

  func push(_ count: Int, slot: AccountSlot = .legacy) {
    let recorder = recorder
    WidgetBadgeReload(suiteName: name, now: { recorder.now }, reload: { recorder.reload() })
      .record(count, for: slot, in: badges)
  }

  func remove() { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
}

struct WidgetBadgeReloadTests {
  @Test func recordsTheCountAndReloadsOnlyWhenItChanged() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    fixture.push(2)
    fixture.recorder.advance(by: 60)
    fixture.push(2)
    #expect(fixture.badges.recorded(for: .legacy) == 2)
    #expect(fixture.recorder.reloads == 1)
    fixture.push(0)
    #expect(fixture.recorder.reloads == 2)
  }

  @Test func reloadsAtMostOnceInFifteenSecondsAcrossRuns() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    fixture.push(1)
    fixture.recorder.advance(by: 14)
    fixture.push(2)
    fixture.push(3, slot: AccountSlot(id: "b"))
    #expect(fixture.recorder.reloads == 1)
    fixture.recorder.advance(by: 1)
    fixture.push(4)
    #expect(fixture.recorder.reloads == 2)
  }

  @Test func aReloadHeldBackIsMadeByTheNextPushAfterTheInterval() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    fixture.push(1)
    fixture.push(2)
    fixture.recorder.advance(by: 15)
    fixture.push(2)
    #expect(fixture.recorder.reloads == 2)
    fixture.recorder.advance(by: 15)
    fixture.push(2)
    #expect(fixture.recorder.reloads == 2)
  }

  @Test func aClockSetBackDoesNotHoldReloadsBack() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    fixture.push(1)
    fixture.recorder.advance(by: -3_600)
    fixture.push(2)
    #expect(fixture.recorder.reloads == 2)
  }
}
