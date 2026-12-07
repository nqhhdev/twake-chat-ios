import Foundation
import Testing

@testable import MatrixData

struct RoomListPagingTests {
  private final class Pages: RoomListPaging, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func recorded() -> [String] { lock.withLock { events } }

    func addOnePage() { lock.withLock { events.append("page") } }
    func resetToOnePage() { lock.withLock { events.append("reset") } }
    func apply(_ filter: RoomListPageFilter) {
      lock.withLock {
        switch filter {
        case .joinedAndInvited: events.append("joined")
        case .name(let pattern): events.append("name \(pattern)")
        }
      }
    }
  }

  @Test func loadMoreAsksForOneMorePage() async {
    let pages = Pages()
    let proxy = RoomListProxy(paging: pages)
    await proxy.loadMoreRooms()
    #expect(pages.recorded() == ["page"])
  }

  @Test func aQuerySetsTheNameFilterAndClearingResetsToOnePage() async {
    let pages = Pages()
    let proxy = RoomListProxy(paging: pages)
    await proxy.setNameFilter("design")
    await proxy.setNameFilter("   ")
    #expect(pages.recorded() == ["name design", "reset", "joined"])
  }
}
