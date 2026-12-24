import Foundation
import MatrixRustSDK

extension MessageIndex {
  static func roomState(roomId: String, authentication: MatrixAuthenticationRepository) async
    -> RoomState
  {
    guard let client = await authentication.clientProxy?.client,
      let room = try? client.getRoom(roomId: roomId)
    else { return .unknown }
    return switch room.membership() {
    case .joined: .joined
    case .left, .banned: .left
    default: .unknown
    }
  }

  static func knownRooms(local: [String], status: Int, body: Data) -> Set<String>? {
    guard status == 200,
      let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      let joined = object["joined_rooms"] as? [String]
    else { return nil }
    return Set(local).union(joined)
  }
}
