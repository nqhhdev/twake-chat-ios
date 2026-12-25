@MainActor
enum SendTurns {
  final class Place {
    fileprivate var isUp: Bool
    fileprivate var waiter: CheckedContinuation<Void, Never>?

    fileprivate init(isUp: Bool) { self.isUp = isUp }
  }

  private static var waiting: [String: [Place]] = [:]

  static func textLine(_ roomId: String) -> String { "text " + roomId }

  static func isBusy(_ roomId: String) -> Bool { waiting[roomId] != nil }

  static func reserve(_ roomId: String) -> Place {
    let place = Place(isUp: !isBusy(roomId))
    if place.isUp {
      waiting[roomId] = []
    } else {
      waiting[roomId]?.append(place)
    }
    return place
  }

  static func wait(for place: Place) async {
    guard !place.isUp else { return }
    await withCheckedContinuation { place.waiter = $0 }
  }

  static func take(_ roomId: String) async {
    await wait(for: reserve(roomId))
  }

  static func release(_ roomId: String) {
    guard waiting[roomId]?.isEmpty == false, let next = waiting[roomId]?.removeFirst() else {
      waiting[roomId] = nil
      return
    }
    next.isUp = true
    next.waiter?.resume()
  }

  static func pass(_ roomId: String) async {
    guard isBusy(roomId) else { return }
    await take(roomId)
    release(roomId)
  }
}
