@MainActor
enum SendTurns {
  private static var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]

  static func isBusy(_ roomId: String) -> Bool { waiting[roomId] != nil }

  static func take(_ roomId: String) async {
    guard waiting[roomId] != nil else {
      waiting[roomId] = []
      return
    }
    await withCheckedContinuation { waiting[roomId]?.append($0) }
  }

  static func release(_ roomId: String) {
    if waiting[roomId]?.isEmpty == false {
      waiting[roomId]?.removeFirst().resume()
    } else {
      waiting[roomId] = nil
    }
  }

  static func pass(_ roomId: String) async {
    guard isBusy(roomId) else { return }
    await take(roomId)
    release(roomId)
  }
}
