import Foundation
import os

public final class ThreadHold: TaskExecutor, @unchecked Sendable {
  private let queue = DispatchQueue(label: "tests.thread-hold", attributes: .concurrent)
  private let own = DispatchSpecificKey<Bool>()
  private let released = DispatchSemaphore(value: 0)
  private let holding = OSAllocatedUnfairLock(initialState: false)

  public init() {
    queue.setSpecific(key: own, value: true)
  }

  public var isHolding: Bool { holding.withLock { $0 } }

  public func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
  }

  public func hold() {
    guard DispatchQueue.getSpecific(key: own) == true else { return }
    holding.withLock { $0 = true }
    _ = released.wait(timeout: .now() + 240)
  }

  public func release() {
    released.signal()
  }
}
