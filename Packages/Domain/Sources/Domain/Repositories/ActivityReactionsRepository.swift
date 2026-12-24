/// The reactions of other people on the user's messages, for the Activity (web D58). As on the web, they come from the
/// history this device already holds (main timeline and threads), so nothing more is asked of the server and a reaction
/// on a message out of that history is not listed.
public protocol ActivityReactionsRepository: Sendable {
  func reactions(inRooms roomIds: [String]) async -> [String: [ActivityReaction]]
}
