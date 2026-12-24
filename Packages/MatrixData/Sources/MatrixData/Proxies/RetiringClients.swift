import Foundation
import os

enum RetiringClients {
  private static let waiting = OSAllocatedUnfairLock<[String: Task<Void, Never>]>(initialState: [:])

  static func add(_ task: Task<Void, Never>, at store: URL) {
    let key = key(store)
    waiting.withLock { $0[key] = task }
  }

  static func end(at store: URL) async {
    let key = key(store)
    let task = waiting.withLock { $0[key] }
    task?.cancel()
    await task?.value
  }

  private static func key(_ store: URL) -> String {
    store.standardizedFileURL.path(percentEncoded: false)
  }
}
