import AppShared
import Domain
import Foundation
import Intents
import Observation
import Room

@MainActor
final class ShareSuggestions {
  struct System {
    var donate: @MainActor (INInteraction) -> Void
    var forget: @MainActor (String) -> Void
    var forgetAll: @MainActor () -> Void

    static let live = System(
      donate: { $0.donate(completion: nil) },
      forget: { INInteraction.delete(with: $0, completion: nil) },
      forgetAll: { INInteraction.deleteAll(completion: nil) })
  }

  static let avatarSize = 96

  var system: System
  var accountUserId: String?
  private var avatars: [MediaReference: Data] = [:]
  private let memoryWarnings: MemoryWarnings

  var cachedAvatarCount: Int { avatars.count }

  init(system: System = .live, notifications: NotificationCenter = .default) {
    self.system = system
    memoryWarnings = MemoryWarnings(notifications)
    memoryWarnings.follow { [weak self] in
      guard let self else { return }
      Task { @MainActor in self.avatars = [:] }
    }
  }

  func follow(_ room: RoomViewModel) {
    withObservationTracking {
      _ = room.sendCount
    } onChange: { [weak self, weak room] in
      Task { @MainActor in
        guard let self, let room else { return }
        self.follow(room)
        await self.suggest(
          roomId: room.roomId, name: room.roomName, avatar: room.roomAvatar, media: room.media)
      }
    }
  }

  func suggest(
    roomId: String, name: String, avatar: MediaReference?, media: any MediaRepository
  ) async {
    let image = await avatarData(avatar, media: media).map { INImage(imageData: $0) }
    let interaction = INInteraction(
      intent: Self.intent(roomId: roomId, name: name, image: image, accountUserId: accountUserId),
      response: nil)
    interaction.direction = .outgoing
    interaction.groupIdentifier = roomId
    system.donate(interaction)
  }

  func suggestCall(roomId: String, name: String, handle: CallHandle, hasVideo: Bool) {
    let interaction = INInteraction(
      intent: Self.callIntent(handle: handle, name: name, hasVideo: hasVideo), response: nil)
    interaction.direction = .outgoing
    interaction.groupIdentifier = roomId
    system.donate(interaction)
  }

  static func callIntent(handle: CallHandle, name: String, hasVideo: Bool) -> INStartCallIntent {
    let person = INPerson(
      personHandle: INPersonHandle(value: handle.value, type: .unknown), nameComponents: nil,
      displayName: name, image: nil, contactIdentifier: nil, customIdentifier: handle.value)
    return INStartCallIntent(
      callRecordFilter: nil, callRecordToCallBack: nil, audioRoute: .unknown,
      destinationType: .normal, contacts: [person],
      callCapability: hasVideo ? .videoCall : .audioCall)
  }

  func forget(_ roomId: String) {
    system.forget(roomId)
  }

  func forgetAll() {
    avatars = [:]
    system.forgetAll()
  }

  static func intent(
    roomId: String, name: String, image: INImage?, accountUserId: String? = nil
  ) -> INSendMessageIntent {
    let me = accountUserId.map {
      INPerson(
        personHandle: INPersonHandle(value: nil, type: .unknown), nameComponents: nil,
        displayName: nil, image: nil, contactIdentifier: nil, customIdentifier: $0, isMe: true)
    }
    let intent = INSendMessageIntent(
      recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
      speakableGroupName: INSpeakableString(spokenPhrase: name), conversationIdentifier: roomId,
      serviceName: nil, sender: me, attachments: nil)
    if let image {
      intent.setImage(image, forParameterNamed: \.speakableGroupName)
    }
    return intent
  }

  private func avatarData(_ avatar: MediaReference?, media: any MediaRepository) async -> Data? {
    guard let avatar else { return nil }
    if let cached = avatars[avatar] { return cached }
    guard
      let data = try? await media.thumbnail(
        avatar, width: Self.avatarSize, height: Self.avatarSize)
    else { return nil }
    avatars[avatar] = data
    return data
  }
}
