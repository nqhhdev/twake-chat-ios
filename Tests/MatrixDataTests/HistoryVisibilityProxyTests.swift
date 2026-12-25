import Domain
import Testing

@testable import MatrixData

struct HistoryVisibilityProxyTests {
  @Test func aNewEncryptedGroupShowsItsHistoryFromTheJoin() {
    let request = PeopleProxy.groupParameters(name: " Team ", inviting: ["@bob:example.org"])
    #expect(request.isEncrypted)
    #expect(String(describing: request.visibility) == "private")
    #expect(String(describing: request.preset) == "privateChat")
    let sent = request.historyVisibilityOverride.map { RoomDetailsProxy.historyVisibility($0) }
    #expect(sent == .joined)
    #expect(request.name == "Team")
    #expect(request.invite == ["@bob:example.org"])
  }

  @Test func everyKnownVisibilityMapsBothWays() {
    let known: [RoomDetails.HistoryVisibility] = [.joined, .invited, .shared, .worldReadable]
    for visibility in known {
      let sent = RoomDetailsProxy.sdkHistoryVisibility(visibility)
      #expect(sent.map { RoomDetailsProxy.historyVisibility($0) } == visibility)
    }
  }

  @Test func anUnknownVisibilityIsKeptAndNeverSent() {
    let read = RoomDetailsProxy.historyVisibility(.custom(value: "org.example.later"))
    #expect(read == .unknown("org.example.later"))
    #expect(RoomDetailsProxy.sdkHistoryVisibility(read) == nil)
  }
}
