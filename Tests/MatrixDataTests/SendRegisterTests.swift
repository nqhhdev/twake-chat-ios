import Testing

@testable import MatrixData

struct SendRegisterTests {
  @Test func holdsAndQueuedEventsCountUntilTheyEnd() {
    let register = SendRegister()
    let release = register.hold()
    register.queue("t1")
    register.queue("t1")
    #expect(register.pending == 2)
    #expect(register.active == 1)
    release()
    release()
    #expect(register.pending == 1)
    register.dequeue("t1")
    register.dequeue("unknown")
    #expect(register.pending == 0)
  }

  @Test func forgettingTheQueueKeepsTheHolds() {
    let register = SendRegister()
    _ = register.hold()
    register.queue("t1")
    register.forgetQueue()
    #expect(register.pending == 1)
    #expect(register.active == 1)
  }

  @Test func changesStartWithTheCurrentState() async {
    let register = SendRegister()
    _ = register.hold()
    var changes = register.changes().makeAsyncIterator()
    #expect(await changes.next() == 1)
  }

  @Test func eventsAlreadyQueuedAreNotCounted() {
    let register = SendRegister()
    let watch = SendQueueWatch(register: register)
    watch.onUpdate(roomId: "!r", update: .newLocalEvent(transactionId: "old"))
    #expect(register.pending == 0)
    watch.replayEnded()
    watch.onUpdate(roomId: "!r", update: .newLocalEvent(transactionId: "new"))
    #expect(register.pending == 1)
    watch.onUpdate(roomId: "!r", update: .sentEvent(transactionId: "new", eventId: "$e"))
    #expect(register.pending == 0)
  }

  @Test func anOldEventCountsOnceItIsBeingSent() {
    let register = SendRegister()
    let watch = SendQueueWatch(register: register)
    watch.onUpdate(roomId: "!r", update: .retryEvent(transactionId: "old"))
    #expect(register.pending == 1)
    watch.onUpdate(roomId: "!r", update: .cancelledLocalEvent(transactionId: "old"))
    #expect(register.pending == 0)
  }

  @Test(arguments: [(true, 1), (false, 0)])
  func onlyARecoverableFailureKeepsTheEventInFlight(isRecoverable: Bool, pending: Int) {
    let register = SendRegister()
    let watch = SendQueueWatch(register: register)
    register.queue("t1")
    watch.onUpdate(
      roomId: "!r",
      update: .sendError(
        transactionId: "t1", error: .genericApiError(msg: "failed"),
        isRecoverable: isRecoverable))
    #expect(register.pending == pending)
  }
}
