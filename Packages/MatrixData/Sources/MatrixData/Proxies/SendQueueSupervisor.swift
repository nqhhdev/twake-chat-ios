import Foundation
import MatrixRustSDK
import Network
import os

struct SendQueueFailure: Sendable, Equatable {
  var isRecoverable: Bool
}

enum SendQueueBackoff {
  static let steps: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(30)]
  static let maxAttempts = 5

  static func delay(for attempts: Int) -> Duration {
    let index = min(max(attempts - 1, 0), steps.count - 1)
    return steps[index]
  }
}

actor SendQueueSupervisor {
  private let enableAll: @Sendable () async -> Void
  private let sleep: @Sendable (Duration) async throws -> Void
  private var queuesOff = false
  private var online = false
  private var foreground = true
  private var attempts = 0
  private var failureGeneration = 0
  private var pending: Task<Void, Never>?
  private(set) var handled = 0

  var isIdle: Bool { pending == nil }

  init<C: Clock>(
    enableAll: @escaping @Sendable () async -> Void,
    clock: C
  ) where C.Duration == Duration {
    self.enableAll = enableAll
    let clock = clock
    self.sleep = { duration in
      try await clock.sleep(for: duration)
    }
  }

  func run(
    failures: AsyncStream<SendQueueFailure>,
    network: AsyncStream<Bool>,
    foreground: AsyncStream<Bool>
  ) async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for await failure in failures {
          await self.receive(failure)
        }
      }
      group.addTask {
        for await online in network {
          await self.receiveNetwork(online)
        }
      }
      group.addTask {
        for await active in foreground {
          await self.receiveForeground(active)
        }
      }
      await group.waitForAll()
    }
    pending?.cancel()
    pending = nil
  }

  func receive(_ failure: SendQueueFailure) {
    defer { handled += 1 }
    guard failure.isRecoverable else { return }
    failureGeneration += 1
    queuesOff = true
    schedule(immediate: attempts == 0)
  }

  func receiveNetwork(_ online: Bool) {
    defer { handled += 1 }
    let becameOnline = online && !self.online
    let wentOffline = !online && self.online
    self.online = online
    if wentOffline {
      pending?.cancel()
      pending = nil
      return
    }
    guard becameOnline else { return }
    attempts = 0
    pending?.cancel()
    pending = nil
    schedule(immediate: true)
  }

  func receiveForeground(_ active: Bool) {
    defer { handled += 1 }
    let becameActive = active && !foreground
    let resigned = !active && foreground
    foreground = active
    if resigned {
      pending?.cancel()
      pending = nil
      return
    }
    guard becameActive else { return }
    schedule(immediate: true)
  }

  private func schedule(immediate: Bool) {
    guard queuesOff, online, foreground, pending == nil else { return }
    guard attempts < SendQueueBackoff.maxAttempts else { return }
    let delay = immediate || attempts == 0 ? Duration.zero : SendQueueBackoff.delay(for: attempts)
    attempts += 1
    let generation = failureGeneration
    pending = Task {
      if delay > .zero {
        try? await sleep(delay)
      }
      guard !Task.isCancelled else { return }
      guard queuesOff, online, foreground else {
        pending = nil
        return
      }
      await enableAll()
      guard !Task.isCancelled else { return }
      pending = nil
      if failureGeneration == generation {
        queuesOff = false
      } else {
        schedule(immediate: false)
      }
    }
  }
}

final class SendQueueErrorBridge: SendQueueRoomErrorListener, @unchecked Sendable {
  private let yield: @Sendable (SendQueueFailure) -> Void

  init(yield: @escaping @Sendable (SendQueueFailure) -> Void) {
    self.yield = yield
  }

  func onError(roomId: String, error: ClientError) {
    yield(SendQueueFailure(isRecoverable: true))
  }
}

final class SendQueueDriver: Sendable {
  private let bridge: SendQueueErrorBridge
  private let handle: TaskHandle
  private let task: Task<Void, Never>
  private let failures: AsyncStream<SendQueueFailure>.Continuation
  private let network: AsyncStream<Bool>.Continuation
  private let foreground: AsyncStream<Bool>.Continuation
  private let stopped = OSAllocatedUnfairLock(initialState: false)

  init(
    client: Client, willEnable: @escaping @Sendable () -> Void,
    clock: ContinuousClock = ContinuousClock()
  ) {
    let failurePipe = AsyncStream<SendQueueFailure>.makeStream(bufferingPolicy: .bufferingNewest(8))
    let networkPipe = SendQueueDriver.networkPaths()
    let foregroundPipe = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
    failures = failurePipe.continuation
    network = networkPipe.continuation
    foreground = foregroundPipe.continuation
    let bridge = SendQueueErrorBridge { failure in
      failurePipe.continuation.yield(failure)
    }
    self.bridge = bridge
    handle = client.subscribeToSendQueueStatus(listener: bridge)
    let supervisor = SendQueueSupervisor(
      enableAll: {
        willEnable()
        await client.enableAllSendQueues(enable: true)
      },
      clock: clock
    )
    task = Task {
      await supervisor.run(
        failures: failurePipe.stream,
        network: networkPipe.stream,
        foreground: foregroundPipe.stream
      )
    }
  }

  func setForeground(_ active: Bool) {
    foreground.yield(active)
  }

  func stop() {
    let already = stopped.withLock { value in
      if value { return true }
      value = true
      return false
    }
    guard !already else { return }
    task.cancel()
    handle.cancel()
    failures.finish()
    network.finish()
    foreground.finish()
  }

  private static func networkPaths() -> (
    stream: AsyncStream<Bool>, continuation: AsyncStream<Bool>.Continuation
  ) {
    let pipe = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { path in
      pipe.continuation.yield(path.status == .satisfied)
    }
    monitor.start(queue: DispatchQueue(label: "org.linagora.twake.send-queue-network"))
    pipe.continuation.onTermination = { _ in
      monitor.cancel()
    }
    return pipe
  }
}
