import Domain
import Intents

struct CallIntentRequest: Sendable, Equatable {
  static let activityType = "INStartCallIntent"

  let handle: CallHandle
  let isVoice: Bool?

  init?(_ intent: INIntent?) {
    guard let intent = intent as? INStartCallIntent, let contacts = intent.contacts,
      contacts.count == 1, let value = contacts[0].personHandle?.value,
      let handle = CallHandle(value)
    else { return nil }
    self.handle = handle
    switch intent.callCapability {
    case .audioCall: isVoice = true
    case .videoCall: isVoice = false
    default: isVoice = nil
    }
  }
}

enum CallPermission: Sendable, Equatable {
  case yes
  case no
  case notNow

  init(_ availability: CallAvailability) {
    switch availability {
    case .available: self = .yes
    case .unavailable: self = .no
    case .unknown: self = .notNow
    }
  }
}
