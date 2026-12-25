import Foundation

@testable import MatrixData

final class FakeActivityRoom: NotificationRoom, ReceiptTimeline, @unchecked Sendable {
  enum Event: Equatable {
    case read(SentReceipt)
    case typing(Bool)
    case unreadFlag(Bool)
    case message
  }

  private let lock = NSLock()
  private var events: [Event] = []

  var sent: [Event] { lock.withLock { events } }

  func markAsRead(receiptType: SentReceipt) async throws { note(.read(receiptType)) }

  func typingNotice(isTyping: Bool) async throws { note(.typing(isTyping)) }

  func setUnreadFlag(newValue: Bool) async throws { note(.unreadFlag(newValue)) }

  func isMarkedUnread() async -> Bool { false }

  func allowsSending(_ rooms: MustEncryptRooms) async -> Bool { true }

  func sendMessage(content: String) async throws { note(.message) }

  private func note(_ event: Event) {
    lock.withLock { events.append(event) }
  }
}
