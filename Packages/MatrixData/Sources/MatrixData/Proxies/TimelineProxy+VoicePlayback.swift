import Domain
import MatrixRustSDK

extension TimelineProxy {
  public func canStillPlay(eventId: String, senderId: String) async -> Bool {
    guard let client = await clientProxy()?.client,
      let room = try? client.getRoom(roomId: roomId), room.membership() == .joined,
      let ignored = try? await client.ignoredUsers(), !ignored.contains(senderId),
      let event = try? await room.loadOrFetchEvent(eventId: eventId),
      case .messageLike(let content)? = try? event.content(),
      case .roomMessage(let type, _) = content, case .audio = type
    else { return false }
    return true
  }
}
