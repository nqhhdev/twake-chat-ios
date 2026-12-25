import Domain
import Foundation
import UIKit

@MainActor
protocol ContinuedTaskScheduling {
  func submit(
    title: String, subtitle: String, started: @escaping @MainActor (any ContinuedTask) -> Void
  ) -> String?
  func withdraw(_ identifier: String)
}

@MainActor
protocol ContinuedTask: AnyObject {
  func report(completed: Int64, total: Int64)
  func onEarlyEnd(_ action: @escaping @MainActor @Sendable () -> Void)
  func complete(success: Bool)
}

@MainActor
final class ContinuedSends: SendContinuing {
  private struct Run {
    let id = UUID()
    var request = ""
    var task: (any ContinuedTask)?
    var progress = ContinuedSendProgress()
    var rooms: Set<String> = []
    var hasFailed = false
    var draining: Task<Void, Never>?
  }

  private final class Send: ContinuedSend {
    private weak var sends: ContinuedSends?
    private let run: UUID
    private let id: UUID

    init(_ sends: ContinuedSends, run: UUID, id: UUID) {
      self.sends = sends
      self.run = run
      self.id = id
    }

    func compressed(_ fraction: Double) {
      sends?.change(run) { $0.compressed(id, fraction) }
    }

    func uploaded(_ fraction: Double) {
      sends?.change(run) { $0.uploaded(id, fraction) }
    }

    func abandon() {
      sends?.abandoned(id, of: run)
    }
  }

  var isActive: () -> Bool = { UIApplication.shared.applicationState == .active }
  var ended: () -> Void = {}
  var isContinuing: Bool { run != nil }
  private var run: Run?
  private let sync: (any SyncLifecycle)?
  private let tasks: (any ContinuedTaskScheduling)?
  private let clock: any Clock<Duration>

  init(
    sync: (any SyncLifecycle)?, tasks: (any ContinuedTaskScheduling)?, clock: any Clock<Duration>
  ) {
    self.sync = sync
    self.tasks = tasks
    self.clock = clock
  }

  func begin(bytes: Int?, roomId: String) -> (any ContinuedSend)? {
    guard let bytes, ContinuedSendProgress.isBig(bytes: bytes), let sync, isActive() else {
      return nil
    }
    if run == nil { start(sync) }
    guard let id = run?.id, let send = run?.progress.add(bytes: bytes) else { return nil }
    run?.rooms.insert(roomId)
    return Send(self, run: id, id: send)
  }

  func end() {
    finish(success: false)
  }

  private func start(_ sync: any SyncLifecycle) {
    guard let tasks else { return }
    let new = Run()
    run = new
    let request = tasks.submit(
      title: String(localized: "Sending attachment"),
      subtitle: String(localized: "Cancel does not stop the send")
    ) { [weak self] task in
      self?.started(task, for: new.id)
    }
    guard let request else {
      run = nil
      return
    }
    run?.request = request
    run?.draining = Task { @MainActor [weak self] in
      await self?.sendsDrained(sync)
      let isBlocked = await sync.hasBlockedSend(in: self?.run?.rooms ?? [])
      guard !Task.isCancelled, let self, let run = self.run else { return }
      finish(success: !isBlocked && !run.hasFailed)
    }
  }

  private func started(_ task: any ContinuedTask, for id: UUID) {
    guard run?.id == id else {
      task.complete(success: false)
      return
    }
    run?.task = task
    task.onEarlyEnd { [weak self] in self?.endedEarly(id) }
    report()
  }

  private func endedEarly(_ id: UUID) {
    guard run?.id == id else { return }
    finish(success: false)
  }

  private func change(_ id: UUID, _ body: (inout ContinuedSendProgress) -> Void) {
    guard run?.id == id, var progress = run?.progress else { return }
    body(&progress)
    run?.progress = progress
    report()
  }

  private func abandoned(_ send: UUID, of id: UUID) {
    guard run?.id == id else { return }
    run?.hasFailed = true
    change(id) { $0.remove(send) }
  }

  private func report() {
    guard let run else { return }
    run.task?.report(completed: run.progress.completed, total: ContinuedSendProgress.units)
  }

  private func finish(success: Bool) {
    guard let finished = run else { return }
    run = nil
    finished.draining?.cancel()
    if let task = finished.task {
      task.complete(success: success)
    } else {
      tasks?.withdraw(finished.request)
    }
    ended()
  }

  private func sendsDrained(_ sync: any SyncLifecycle) async {
    while !Task.isCancelled {
      for await count in await sync.pendingSendCounts() {
        guard count > 0 else { break }
      }
      try? await clock.sleep(for: AppLifecycle.sendSettleDelay)
      var latest = 0
      for await count in await sync.pendingSendCounts() {
        latest = count
        break
      }
      if latest == 0 { return }
    }
  }
}
