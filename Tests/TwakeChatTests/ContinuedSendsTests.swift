import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

@testable import TwakeChat

@MainActor
final class FakeContinuedTask: ContinuedTask {
  private(set) var reports: [Int64] = []
  private(set) var completions: [Bool] = []
  private var earlyEnd: (@MainActor @Sendable () -> Void)?

  func report(completed: Int64, total: Int64) { reports.append(completed) }

  func onEarlyEnd(_ action: @escaping @MainActor @Sendable () -> Void) { earlyEnd = action }

  func complete(success: Bool) { completions.append(success) }

  func endEarly() { earlyEnd?() }
}

@MainActor
final class FakeContinuedTasks: ContinuedTaskScheduling {
  var refuses = false
  private(set) var titles: [String] = []
  private(set) var withdrawn: [String] = []
  private var launches: [@MainActor (any ContinuedTask) -> Void] = []

  func submit(
    title: String, subtitle: String, started: @escaping @MainActor (any ContinuedTask) -> Void
  ) -> String? {
    guard !refuses else { return nil }
    titles.append(title)
    launches.append(started)
    return "request-\(titles.count)"
  }

  func withdraw(_ identifier: String) { withdrawn.append(identifier) }

  @discardableResult
  func launch(_ index: Int = 0) -> FakeContinuedTask {
    let task = FakeContinuedTask()
    launches[index](task)
    return task
  }
}

actor PendingSendsSync: SyncLifecycle {
  private(set) var calls: [String] = []
  private var pending = 1
  private var watchers: [AsyncStream<Int>.Continuation] = []
  private var blocked: Set<String> = []

  func block(_ roomId: String) { blocked.insert(roomId) }

  func hasBlockedSend(in roomIds: Set<String>) async -> Bool {
    !blocked.isDisjoint(with: roomIds)
  }

  func pauseSync() async { calls.append("pause") }
  func resumeSync() async { calls.append("resume") }
  func setSendQueueForeground(_ active: Bool) async {
    calls.append(active ? "foreground" : "background")
  }

  func pendingSendCounts() async -> AsyncStream<Int> {
    let pipe = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
    watchers.append(pipe.continuation)
    pipe.continuation.yield(pending)
    return pipe.stream
  }

  func send(_ count: Int) {
    pending = count
    for watcher in watchers { watcher.yield(count) }
  }
}

@MainActor
struct ContinuedSendsTests {
  private let sync = PendingSendsSync()
  private let tasks = FakeContinuedTasks()
  private let clock = TestClock()
  private let big = ContinuedSendProgress.minimumBytes

  private func sends(tasks: (any ContinuedTaskScheduling)?) -> ContinuedSends {
    let sends = ContinuedSends(sync: sync, tasks: tasks, clock: clock)
    sends.isActive = { true }
    return sends
  }

  private func drain(until condition: () -> Bool) async {
    await sync.send(0)
    await waitUntil {
      clock.advance(by: AppLifecycle.sendSettleDelay)
      return condition()
    }
  }

  @Test func aBigSendInTheForegroundStartsOneTask() {
    let sends = sends(tasks: tasks)
    #expect(sends.begin(bytes: big, roomId: "!r") != nil)
    #expect(sends.begin(bytes: big, roomId: "!r") != nil)
    #expect(tasks.titles == ["Sending attachment"])
    #expect(sends.isContinuing)
  }

  @Test func aSmallSendOrOneOutsideTheForegroundStartsNothing() {
    let sends = sends(tasks: tasks)
    #expect(sends.begin(bytes: big - 1, roomId: "!r") == nil)
    #expect(sends.begin(bytes: nil, roomId: "!r") == nil)
    sends.isActive = { false }
    #expect(sends.begin(bytes: big, roomId: "!r") == nil)
    #expect(tasks.titles.isEmpty)
  }

  @Test func beforeIOS26NothingChanges() {
    let sends = sends(tasks: nil)
    #expect(sends.begin(bytes: big, roomId: "!r") == nil)
    #expect(!sends.isContinuing)
  }

  @Test func aRefusedRequestLeavesTheSendAsItWas() {
    tasks.refuses = true
    let sends = sends(tasks: tasks)
    #expect(sends.begin(bytes: big, roomId: "!r") == nil)
    #expect(!sends.isContinuing)
  }

  @Test func theTaskShowsCompressionAndUpload() {
    let sends = sends(tasks: tasks)
    let send = sends.begin(bytes: big, roomId: "!r")
    send?.compressed(0.5)
    let task = tasks.launch()
    send?.compressed(1)
    send?.uploaded(0.5)
    #expect(task.reports == [150, 300, 650])
  }

  @Test func theTaskEndsOnceWhenNothingIsLeftToSend() async {
    let sends = sends(tasks: tasks)
    let send = sends.begin(bytes: big, roomId: "!r")
    let task = tasks.launch()
    await drain { !task.completions.isEmpty }
    send?.uploaded(1)
    sends.end()
    task.endEarly()
    #expect(task.completions == [true])
    #expect(!sends.isContinuing)
  }

  @Test func aBlockedSendEndsTheTaskAsNotSent() async {
    let sends = sends(tasks: tasks)
    _ = sends.begin(bytes: big, roomId: "!r")
    let task = tasks.launch()
    await sync.block("!r")
    await drain { !task.completions.isEmpty }
    #expect(task.completions == [false])
  }

  @Test func aFailedUploadEndsTheTaskAsNotSent() async {
    let sends = sends(tasks: tasks)
    let failed = sends.begin(bytes: big, roomId: "!r")
    let sent = sends.begin(bytes: big, roomId: "!r")
    let task = tasks.launch()
    failed?.abandon()
    sent?.uploaded(1)
    await drain { !task.completions.isEmpty }
    #expect(task.completions == [false])
  }

  @Test func anEarlyEndEndsOnlyTheTask() async {
    let sends = sends(tasks: tasks)
    let send = sends.begin(bytes: big, roomId: "!r")
    let task = tasks.launch()
    task.endEarly()
    task.endEarly()
    send?.uploaded(1)
    #expect(task.completions == [false])
    #expect(!sends.isContinuing)
    #expect(await sync.calls.isEmpty)
  }

  @Test func endingBeforeTheTaskStartsWithdrawsTheRequest() {
    let sends = sends(tasks: tasks)
    _ = sends.begin(bytes: big, roomId: "!r")
    sends.end()
    sends.end()
    #expect(tasks.withdrawn == ["request-1"])
    #expect(tasks.launch().completions == [false])
  }

  @Test func aLaterSendGetsItsOwnTaskAndTheOldOneIsNotTouched() {
    let sends = sends(tasks: tasks)
    let old = sends.begin(bytes: big, roomId: "!r")
    let first = tasks.launch()
    sends.end()
    _ = sends.begin(bytes: big, roomId: "!r")
    let second = tasks.launch(1)
    old?.uploaded(1)
    first.endEarly()
    #expect(second.completions.isEmpty)
    #expect(second.reports == [0])
  }

  @Test func signingOutEndsTheTask() async {
    let lifecycle = AppLifecycle(
      sync: sync, push: PushCenter(repository: nil), clock: clock, continuedTasks: tasks)
    lifecycle.continuedSends.isActive = { true }
    _ = lifecycle.continuedSends.begin(bytes: big, roomId: "!r")
    let task = tasks.launch()
    await lifecycle.stop()
    #expect(task.completions == [false])
  }
}
