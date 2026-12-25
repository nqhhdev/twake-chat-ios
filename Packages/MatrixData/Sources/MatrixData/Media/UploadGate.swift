import Foundation
import os

final class UploadGate: Sendable {
  private struct State {
    var isClosed = false
    var running: [UUID: @Sendable () -> Void] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func check() throws {
    if state.withLock({ $0.isClosed }) { throw CancellationError() }
  }

  func close() {
    let running = state.withLock { state in
      state.isClosed = true
      return Array(state.running.values)
    }
    for cancel in running { cancel() }
  }

  func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try check()
    let task = Task { try await work() }
    let id = UUID()
    let isClosed = state.withLock { state in
      state.running[id] = { task.cancel() }
      return state.isClosed
    }
    if isClosed { task.cancel() }
    defer { state.withLock { $0.running[id] = nil } }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
