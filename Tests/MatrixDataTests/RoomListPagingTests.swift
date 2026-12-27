import AppShared
import Foundation
import Testing
import os

@testable import MatrixData

struct RoomListPagingTests {
  @Test func loadMoreAsksTheSDKControllerForOneMorePage() async {
    let controller = PageCountingController()
    let roomList = RoomListProxy(
      authentication: MatrixAuthenticationRepository.forTests(
        storeDirectory: FileManager.default.temporaryDirectory
          .appending(path: "RoomListPagingTests-\(UUID().uuidString)"),
        sessionStore: KeychainSessionStore(
          service: "app.twake.ios.chat.tests.paging", accessGroup: "tests",
          items: InMemoryKeychainItems()),
        lockHolderName: "tests"))
    await roomList.loadMore()
    await roomList.follow(pages: controller)

    await roomList.loadMore()

    #expect(controller.added == 1)
    await roomList.loadMore()
    #expect(controller.added == 2)
    await roomList.follow(pages: nil)
    await roomList.loadMore()
    #expect(controller.added == 2)
  }
}

private final class PageCountingController: RoomListPaging {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var added: Int { count.withLock { $0 } }

  func addOnePage() {
    count.withLock { $0 += 1 }
  }
}
