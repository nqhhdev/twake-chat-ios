struct RestoreScroll {
  enum Action: Equatable {
    case wait, scrollAgain, place, giveUp
  }

  static let interval = Duration.milliseconds(100)
  static let checksBeforeRetry = 5
  static let checksBeforeGivingUp = 15

  private var checks = 0

  mutating func next(isShown: Bool) -> Action {
    if isShown { return .place }
    checks += 1
    if checks == Self.checksBeforeRetry { return .scrollAgain }
    return checks < Self.checksBeforeGivingUp ? .wait : .giveUp
  }
}
