import Domain

struct CallAvailabilityHold {
  static let lifetime: Duration = .seconds(60)

  private var held: (userId: String, answer: CallAvailability, at: ContinuousClock.Instant)?

  mutating func keep(
    _ answer: CallAvailability, for userId: String, at now: ContinuousClock.Instant
  ) {
    held = answer == .available ? nil : (userId, answer, now)
  }

  func answer(for userId: String, at now: ContinuousClock.Instant) -> CallAvailability? {
    guard let held, held.userId == userId, now - held.at < Self.lifetime else { return nil }
    return held.answer
  }
}
