import Domain
import Foundation

extension RoomViewModel {
  func voiceTrack(of message: TimelineMessage, id: String) -> VoiceTrack {
    VoiceTrack(
      id: id, roomId: roomId, senderName: message.senderName, roomName: roomName,
      isOwn: message.isOwn,
      load: { await self.file(of: message) },
      picture: {
        guard let avatar = message.senderAvatar ?? self.roomAvatar else { return nil }
        return await self.picture(avatar)
      },
      playsOn: { self.display().playsNextVoiceMessage },
      isStillPlayable: {
        guard let eventId = message.eventId else { return false }
        return await self.repository.canStillPlay(eventId: eventId, senderId: message.senderId)
      },
      next: { isPlayed in
        guard message.voice != nil, case .loaded(let items) = self.state,
          let following = VoiceQueue.next(
            after: id, in: items, threadRootId: self.threadRootId, isPlayed: isPlayed),
          let followingId = VoiceQueue.id(of: following)
        else { return nil }
        return self.voiceTrack(of: following, id: followingId)
      })
  }
}
