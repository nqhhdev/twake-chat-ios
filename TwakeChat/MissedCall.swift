import AppShared
import Domain
import Foundation
@preconcurrency import UserNotifications

protocol MissedCallNotifications: DeliveredNotifications {
  func add(_ request: UNNotificationRequest) async throws
}

enum MissedCall {
  static let category = "missed-call"
  static let callBackAction = "call-back"
  static let messageAction = "message"
  static let isVoiceKey = "missed_call_is_voice"

  static func identifier(eventId: String) -> String { "missed-call.\(eventId)" }

  static func request(_ ring: CallRing, userId: String, accountLabel: String?)
    -> UNNotificationRequest
  {
    let content = UNMutableNotificationContent()
    content.title = ring.roomName
    content.subtitle = AccountLabel.subtitle("", account: accountLabel)
    content.body =
      ring.isVoice
      ? String(localized: "Missed voice call") : String(localized: "Missed video call")
    content.sound = .default
    content.threadIdentifier = ring.roomId
    content.categoryIdentifier = category
    var userInfo: [String: Any] = [
      PushPayload.roomIdKey: ring.roomId, PushPayload.eventIdKey: ring.eventId,
      PushPayload.userIdKey: userId,
    ]
    if ring.isKindKnown { userInfo[isVoiceKey] = ring.isVoice }
    content.userInfo = userInfo
    return UNNotificationRequest(
      identifier: identifier(eventId: ring.eventId), content: content, trigger: nil)
  }

  static var notificationCategory: UNNotificationCategory {
    UNNotificationCategory(
      identifier: category,
      actions: [
        UNNotificationAction(
          identifier: callBackAction, title: String(localized: "Call back"),
          options: [.foreground]),
        UNNotificationAction(
          identifier: messageAction, title: String(localized: "Message"), options: [.foreground]),
      ], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: String(localized: "Missed call"),
      options: [])
  }
}
