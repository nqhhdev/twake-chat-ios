protocol TimelineReadTarget: Sendable {
  func send(_ receipt: TimelineRead.Receipt) async
  func isMarkedUnread() async -> Bool
  func clearUnreadFlag() async
}

enum TimelineRead {
  enum Receipt: Equatable, Sendable {
    case read
    case fullyRead
  }

  static func acknowledge(_ target: any TimelineReadTarget) async {
    await target.send(.read)
    await target.send(.fullyRead)
    if await target.isMarkedUnread() {
      await target.clearUnreadFlag()
    }
  }
}
