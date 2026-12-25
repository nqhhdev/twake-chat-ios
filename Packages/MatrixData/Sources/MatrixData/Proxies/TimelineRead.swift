import Domain

protocol TimelineReadTarget: Sendable {
  func send(_ receipt: TimelineRead.Receipt) async
  func isMarkedUnread() async -> Bool
  func clearUnreadFlag() async
}

enum TimelineRead {
  enum Receipt: Equatable, Sendable {
    case read
    case readPrivate
    case fullyRead
  }

  static func acknowledge(_ target: any TimelineReadTarget, policy: ReceiptPolicy) async {
    await target.send(policy.sendsPublicReceipts ? .read : .readPrivate)
    await target.send(.fullyRead)
    if await target.isMarkedUnread() {
      await target.clearUnreadFlag()
    }
  }
}
