import DomainTestSupport
import Testing

private actor Holder {
  func hold(on threads: ThreadHold) {
    threads.hold()
  }
}

struct ThreadHoldTests {
  @Test func anActorCalledUnderItIsHeldOnItsOwnThreadsUntilReleased() async {
    let threads = ThreadHold()
    let call = Task {
      await withTaskExecutorPreference(threads) { await Holder().hold(on: threads) }
    }
    await waitUntil { threads.isHolding }
    threads.release()
    await call.value
  }

  @Test func aThreadOfTheSharedPoolIsNeverHeld() async {
    let threads = ThreadHold()
    await Holder().hold(on: threads)
    #expect(!threads.isHolding)
  }
}
