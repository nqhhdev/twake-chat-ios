import Foundation

enum PinnedEvents {
  static func load<T: Sendable>(
    ids: [String], limit: Int = 4, fetch: @escaping @Sendable (String) async -> T?
  ) async -> [T] {
    let width = max(limit, 1)
    return await withTaskGroup(of: (Int, T?).self) { group in
      var next = 0
      while next < min(width, ids.count) {
        let index = next
        let id = ids[index]
        next += 1
        group.addTask { (index, await fetch(id)) }
      }
      var slots: [T?] = Array(repeating: nil, count: ids.count)
      for await (index, value) in group {
        slots[index] = value
        if next < ids.count {
          let index = next
          let id = ids[index]
          next += 1
          group.addTask { (index, await fetch(id)) }
        }
      }
      return slots.compactMap { $0 }
    }
  }
}
