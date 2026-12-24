enum ConcurrentRoomWork {
  static let limit = 4

  static func collect<Value: Sendable>(
    _ roomIds: [String], _ work: @escaping @Sendable (String) async -> Value?
  ) async -> [String: Value] {
    await withTaskGroup(of: (String, Value?).self) { group in
      var waiting = roomIds.makeIterator()
      func addNext() {
        guard let roomId = waiting.next() else { return }
        _ = group.addTaskUnlessCancelled { (roomId, await work(roomId)) }
      }
      for _ in 0..<limit { addNext() }
      var values: [String: Value] = [:]
      for await (roomId, value) in group {
        values[roomId] = value
        addNext()
      }
      return values
    }
  }
}
