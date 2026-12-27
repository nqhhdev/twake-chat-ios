struct PendingScroll: Equatable {
  enum Step: Equatable {
    case missed(MissedScroll)
    case restore(rowId: String, offset: Double)
  }

  static let settle = Duration.milliseconds(500)

  let step: Step
  let actions: Int

  func isCurrent(_ readerActions: Int) -> Bool { actions == readerActions }
}
