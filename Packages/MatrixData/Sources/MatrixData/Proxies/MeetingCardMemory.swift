import AppShared
import Domain
import Foundation

final class MeetingCardMemory: Sendable {
  let cards: MeetingCards
  private let warnings: MemoryWarnings

  init(_ notifications: NotificationCenter = .default) {
    let cards = MeetingCards()
    self.cards = cards
    warnings = MemoryWarnings(notifications)
    warnings.follow { Task { await cards.trimMemory() } }
  }
}
