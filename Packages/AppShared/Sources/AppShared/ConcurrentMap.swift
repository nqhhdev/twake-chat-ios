extension Array where Element: Sendable {
  public func concurrentMap<T: Sendable>(
    atMost limit: Int, _ transform: @escaping @Sendable (Element) async -> T
  ) async -> [T] {
    await withTaskGroup(of: (Int, T).self) { group in
      var results = [T?](repeating: nil, count: count)
      for (index, value) in enumerated() {
        if index >= limit, let (done, result) = await group.next() {
          results[done] = result
        }
        group.addTask { (index, await transform(value)) }
      }
      for await (done, result) in group {
        results[done] = result
      }
      return results.compactMap { $0 }
    }
  }
}
