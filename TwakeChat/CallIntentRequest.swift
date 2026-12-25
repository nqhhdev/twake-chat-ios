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
