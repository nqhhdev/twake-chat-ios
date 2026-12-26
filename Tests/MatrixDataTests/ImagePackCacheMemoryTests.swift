import AppShared
import Foundation
import Testing

@testable import MatrixData

struct ImagePackCacheMemoryTests {
  @Test(.timeLimit(.minutes(1))) func aMemoryWarningDropsTheForeignPacks() async {
    let notifications = NotificationCenter()
    let cache = ImagePackCache(notifications: notifications)
    _ = await cache.foreignPacks(accountId: "@a:x", accountData: "{}") { [] }
    #expect(await cache.cachedForeignCount == 1)

    notifications.post(name: MemoryWarnings.name, object: nil)

    while await cache.cachedForeignCount != 0 { await Task.yield() }
  }
}
