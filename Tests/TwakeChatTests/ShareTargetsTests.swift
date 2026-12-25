import Domain
import Testing

@testable import TwakeChat

@MainActor
struct ShareTargetsTests {
  private func room(_ index: Int, invite: Bool = false) -> RoomSummary {
    RoomSummary(
      id: "!\(index):example.org", name: "Room \(index)", lastMessageText: nil,
      lastMessageSender: nil, lastActivity: nil, isInvite: invite)
  }

  @Test func aSearchAddsTheRoomsBeyondTheLoadedPage() {
    let loaded = (0..<200).map { room($0) }
    let targets = ShareTargetSheet.targets(
      loaded, found: [room(20), room(900), room(901, invite: true)], query: "Room 90")
    #expect(targets.map(\.id) == ["!90:example.org", "!900:example.org"])
  }

  @Test func withoutSearchTextOnlyTheLoadedRoomsShow() {
    let targets = ShareTargetSheet.targets([room(1)], found: [room(900)], query: " ")
    #expect(targets.map(\.id) == ["!1:example.org"])
  }
}
