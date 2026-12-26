import Foundation
import Testing

@testable import Domain

struct PresenceStoreTests {
  private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var answer: PresenceReading = .presence(Presence(isOnline: true))

    func next() -> PresenceReading {
      lock.withLock {
        count += 1
        return answer
      }
    }

    var requests: Int { lock.withLock { count } }
  }

  @Test func twentyConcurrentAsksForOneUserSendOneRequest() async {
    let reads = Reads()
    let store = PresenceStore { _ in
      let answer = reads.next()
      try? await Task.sleep(for: .milliseconds(30))
      return answer
    }
    let results = await withTaskGroup(of: Presence?.self) { group in
      for _ in 0..<20 {
        group.addTask { await store.presence(of: "@bob:example.org") }
      }
      var found: [Presence?] = []
      for await presence in group { found.append(presence) }
      return found
    }
    #expect(reads.requests == 1)
    #expect(results.allSatisfy { $0 == Presence(isOnline: true) })
  }

  @Test func aSecondAskInsideTheTTLSendsNoRequest() async {
    let reads = Reads()
    let store = PresenceStore { _ in reads.next() }
    let now = ContinuousClock.now
    _ = await store.presence(of: "@bob:example.org", now: now)
    _ = await store.presence(
      of: "@bob:example.org", now: now.advanced(by: .seconds(59)))
    #expect(reads.requests == 1)
  }

  @Test func aMemoryTrimDropsTheCachedPresence() async {
    let reads = Reads()
    let store = PresenceStore { _ in reads.next() }
    _ = await store.presence(of: "@bob:example.org")
    await store.trimMemory()
    _ = await store.presence(of: "@bob:example.org")
    #expect(reads.requests == 2)
  }

  @Test func anOpenDirectChatExpiresAfterFifteenSeconds() async {
    let reads = Reads()
    let store = PresenceStore { _ in reads.next() }
    let now = ContinuousClock.now
    _ = await store.presence(
      of: "@bob:example.org", freshness: PresenceStore.openDirectFreshness, now: now)
    _ = await store.presence(
      of: "@bob:example.org", freshness: PresenceStore.openDirectFreshness,
      now: now.advanced(by: .seconds(14)))
    #expect(reads.requests == 1)
    _ = await store.presence(
      of: "@bob:example.org", freshness: PresenceStore.openDirectFreshness,
      now: now.advanced(by: .seconds(15)))
    #expect(reads.requests == 2)
  }

  @Test func aDisabledServerSendsNoFurtherRequests() async {
    let reads = Reads()
    reads.answer = .disabled
    let store = PresenceStore { _ in reads.next() }
    #expect(await store.presence(of: "@bob:example.org") == nil)
    #expect(await store.presence(of: "@eve:example.org") == nil)
    #expect(reads.requests == 1)
  }

  @Test func fiveOfflineAnswersWithNoLastActiveStopTheSession() async {
    let reads = Reads()
    reads.answer = .presence(Presence(isOnline: false))
    let store = PresenceStore { _ in reads.next() }
    let now = ContinuousClock.now
    for index in 0..<5 {
      _ = await store.presence(
        of: "@u\(index):example.org", now: now.advanced(by: .seconds(index)))
    }
    _ = await store.presence(of: "@next:example.org", now: now.advanced(by: .seconds(6)))
    #expect(reads.requests == 5)
    #expect(await store.presence(of: "@bob:example.org") == nil)
  }

  @Test func anOnlineAnswerBreaksTheOfflineStreak() async {
    let reads = Reads()
    reads.answer = .presence(Presence(isOnline: false))
    let store = PresenceStore { _ in reads.next() }
    let now = ContinuousClock.now
    for index in 0..<4 {
      _ = await store.presence(
        of: "@u\(index):example.org", now: now.advanced(by: .seconds(index)))
    }
    reads.answer = .presence(Presence(isOnline: true))
    _ = await store.presence(of: "@on:example.org", now: now.advanced(by: .seconds(4)))
    reads.answer = .presence(Presence(isOnline: false))
    _ = await store.presence(of: "@off:example.org", now: now.advanced(by: .seconds(5)))
    #expect(reads.requests == 6)
  }

  @Test func aBackgroundedAppSendsNoRequest() async {
    let reads = Reads()
    let store = PresenceStore(read: { _ in reads.next() }, isActive: { false })
    #expect(await store.presence(of: "@bob:example.org") == nil)
    #expect(reads.requests == 0)
  }

  @Test func atMostFourRequestsRunTogether() async {
    let gate = Gate()
    let store = PresenceStore { _ in
      await gate.enter()
      try? await Task.sleep(for: .milliseconds(40))
      await gate.leave()
      return .presence(Presence(isOnline: true))
    }
    await withTaskGroup(of: Void.self) { group in
      for index in 0..<8 {
        group.addTask { _ = await store.presence(of: "@u\(index):example.org") }
      }
    }
    #expect(await gate.peak <= PresenceStore.maxConcurrentRequests)
    #expect(await gate.peak >= 1)
  }

  @Test func forbiddenAndNotFoundParseAsDisabled() {
    #expect(PresenceReading.parse(status: 403, body: Data()) == .disabled)
    #expect(PresenceReading.parse(status: 404, body: Data()) == .disabled)
    let body = Data(#"{"errcode":"M_FORBIDDEN"}"#.utf8)
    #expect(PresenceReading.parse(status: 200, body: body) == .disabled)
    let online = Data(#"{"presence":"online","currently_active":true}"#.utf8)
    #expect(
      PresenceReading.parse(status: 200, body: online)
        == .presence(Presence(isOnline: true, lastActive: nil, statusMessage: nil)))
  }
}

private actor Gate {
  private var current = 0
  private(set) var peak = 0

  func enter() {
    current += 1
    peak = max(peak, current)
  }

  func leave() {
    current -= 1
  }
}
