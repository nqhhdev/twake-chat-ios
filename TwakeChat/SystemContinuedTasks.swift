import BackgroundTasks
import Foundation

enum SystemContinuedTasks {
  @MainActor static func make() -> (any ContinuedTaskScheduling)? {
    guard #available(iOS 26, *) else { return nil }
    return ContinuedProcessingScheduler()
  }
}

@available(iOS 26, *)
@MainActor
private final class ContinuedProcessingScheduler: ContinuedTaskScheduling {
  func submit(
    title: String, subtitle: String, started: @escaping @MainActor (any ContinuedTask) -> Void
  ) -> String? {
    guard let bundle = Bundle.main.bundleIdentifier else { return nil }
    let identifier = "\(bundle).send.\(UUID().uuidString)"
    let isRegistered = BGTaskScheduler.shared.register(
      forTaskWithIdentifier: identifier, using: .main
    ) { task in
      guard let task = task as? BGContinuedProcessingTask else {
        task.setTaskCompleted(success: false)
        return
      }
      nonisolated(unsafe) let continued = task
      MainActor.assumeIsolated { started(ContinuedProcessing(continued)) }
    }
    guard isRegistered else { return nil }
    let request = BGContinuedProcessingTaskRequest(
      identifier: identifier, title: title, subtitle: subtitle)
    request.strategy = .fail
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      return nil
    }
    return identifier
  }

  func withdraw(_ identifier: String) {
    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
  }
}

@available(iOS 26, *)
@MainActor
private final class ContinuedProcessing: ContinuedTask {
  private let task: BGContinuedProcessingTask

  init(_ task: BGContinuedProcessingTask) {
    self.task = task
  }

  func report(completed: Int64, total: Int64) {
    task.progress.totalUnitCount = total
    task.progress.completedUnitCount = completed
  }

  func onEarlyEnd(_ action: @escaping @MainActor @Sendable () -> Void) {
    task.expirationHandler = { @Sendable in
      Task { @MainActor in action() }
    }
  }

  func complete(success: Bool) {
    task.setTaskCompleted(success: success)
  }
}
