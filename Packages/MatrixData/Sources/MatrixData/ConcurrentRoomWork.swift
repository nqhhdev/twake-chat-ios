import Foundation

enum ConcurrentRoomWork {
  static let limit = 4

  static func collect<T: Sendable>(
    _ ids: [String], _ work: @escaping @Sendable (String) async -> T
  ) async -> [T] {
    await withTaskGroup(of: T.self) { group in
      var index = 0
      func enqueue() {
        guard index < ids.count, !Task.isCancelled else { return }
        let id = ids[index]
        index += 1
        group.addTask { await work(id) }
      }
      for _ in 0..<min(limit, ids.count) { enqueue() }
      var all: [T] = []
      while let value = await group.next() {
        all.append(value)
        if Task.isCancelled { break }
        enqueue()
      }
      return all
    }
  }
}
