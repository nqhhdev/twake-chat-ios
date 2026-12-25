import Domain
import Foundation

extension RoomViewModel {
  private func liveAnswer(eventId: String, senderId: String) -> VoicePlayability? {
    guard isOnScreen, isSceneActive, !isLeft, !isClosedThread, place == nil,
      case .loaded(let items) = state
    else { return nil }
    let isThere = items.contains { item in
      guard case .message(let message) = item.kind, message.eventId == eventId,
        case .audio = message.body
      else { return false }
      return true
    }
    return isThere && senderId != blockedUserId ? .playable : .gone
  }

  func voiceTrack(of message: TimelineMessage, id: String) -> VoiceTrack {
    VoiceTrack(
      id: id, roomId: roomId, senderName: message.senderName, roomName: roomName,
      isOwn: message.isOwn,
      load: { await self.file(of: message) },
      mayLoad: {
        if self.mediaGate.downloadsNow { return true }
        guard let reference = message.media else { return false }
        return await self.media.hasFile(reference)
      },
      picture: {
        guard let avatar = message.senderAvatar ?? self.roomAvatar else { return nil }
        return await self.picture(avatar)
      },
      playsOn: { self.display().playsNextVoiceMessage },
      canStillPlay: {
        guard let eventId = message.eventId else { return .unreadable }
        if let answer = self.liveAnswer(eventId: eventId, senderId: message.senderId) {
          return answer
        }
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
