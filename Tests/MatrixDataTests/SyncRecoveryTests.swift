import Foundation
import Testing

@testable import MatrixData

struct SyncRecoveryTests {
  private actor Recorder {
    private(set) var starts = 0
    private(set) var delays: [Duration] = []

    func start() { starts += 1 }
    func note(_ delay: Duration) { delays.append(delay) }
  }

  private actor Gate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var parked = 0

    func wait() async {
      await withCheckedContinuation { continuation in
        continuations.append(continuation)
        parked += 1
      }
    }

    func release() {
      let pending = continuations
      continuations.removeAll()
      for waiter in pending { waiter.resume() }
    }
  }

  private func until(_ condition: () async -> Bool) async {
    for _ in 0..<10_000 {
      if await condition() { return }
      await Task.yield()
    }
  }

  @Test func errorRestartsAfterTheBackoff() async {
    let recorder = Recorder()
    let recovery = SyncRecovery(
      start: { await recorder.start() }, sleep: { await recorder.note($0) })
    await recovery.receive(.error)
    await until { await recorder.starts == 1 }
    #expect(await recorder.delays == [.seconds(1)])
    #expect(await recorder.starts == 1)
  }

  @Test func laterErrorsWaitLongerThenStayAtThirtySeconds() async {
    let recorder = Recorder()
    let recovery = SyncRecovery(
      start: { await recorder.start() }, sleep: { await recorder.note($0) })
    for expected in 1...5 {
      await recovery.receive(.error)
      await until { await recorder.starts == expected }
    }
    #expect(
      await recorder.delays == [.seconds(1), .seconds(2), .seconds(5), .seconds(30), .seconds(30)])
  }

  @Test func runningResetsTheBackoff() async {
    let recorder = Recorder()
    let recovery = SyncRecovery(
      start: { await recorder.start() }, sleep: { await recorder.note($0) })
    await recovery.receive(.error)
    await until { await recorder.starts == 1 }
    await recovery.receive(.running)
    await recovery.receive(.error)
    await until { await recorder.starts == 2 }
    #expect(await recorder.delays == [.seconds(1), .seconds(1)])
  }

  @Test func terminatedDoesNotRestart() async {
    let recorder = Recorder()
    let recovery = SyncRecovery(
      start: { await recorder.start() }, sleep: { await recorder.note($0) })
    await recovery.receive(.terminated)
    await Task.yield()
    #expect(await recorder.starts == 0)
    #expect(await recorder.delays.isEmpty)
  }

  @Test func offlineDoesNotRestart() async {
    let recorder = Recorder()
    let recovery = SyncRecovery(
      start: { await recorder.start() }, sleep: { await recorder.note($0) })
    await recovery.receive(.offline)
    await Task.yield()
    #expect(await recorder.starts == 0)
    #expect(await recorder.delays.isEmpty)
  }

  @Test func terminatedCancelsAPendingRestart() async {
    let recorder = Recorder()
    let gate = Gate()
    let recovery = SyncRecovery(
      start: { await recorder.start() },
      sleep: { delay in
        await recorder.note(delay)
        await gate.wait()
      })
    await recovery.receive(.error)
    await until { await gate.parked == 1 }
    await recovery.receive(.terminated)
    await gate.release()
    for _ in 0..<100 { await Task.yield() }
    #expect(await recorder.starts == 0)
    #expect(await recorder.delays == [.seconds(1)])
  }
}
