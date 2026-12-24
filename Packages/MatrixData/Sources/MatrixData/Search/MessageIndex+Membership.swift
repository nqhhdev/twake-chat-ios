import MatrixRustSDK

extension MessageIndex {
  static func hasLeft(roomId: String, authentication: MatrixAuthenticationRepository) async -> Bool
  {
    guard let client = await authentication.clientProxy?.client,
      let room = try? client.getRoom(roomId: roomId)
    else { return false }
    let membership = room.membership()
    return membership == .left || membership == .banned
  }
}
