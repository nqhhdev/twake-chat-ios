import Testing

@testable import MatrixData

struct SendRegisterTests {
  private let register = SendRegister()

  private var watch: SendQueueWatch {
    let watch = SendQueueWatch(register: register)
    watch.replayEnded()
    return watch
  }

  private func fail(_ transactionId: String, recoverably: Bool) {
    watch.onUpdate(
      roomId: "!r",
      update: .sendError(
        transactionId: transactionId, error: .genericApiError(msg: "failed"),
        isRecoverable: recoverably))
  }

  private func add(_ transactionId: String, to roomId: String = "!r") {
    watch.onUpdate(roomId: roomId, update: .newLocalEvent(transactionId: transactionId))
  }

  @Test func holdsAndQueuedEventsCountUntilTheyEnd() {
    let release = register.hold()
    add("t1")
    #expect(register.pending == 2)
    #expect(register.active == 1)
    release()
    release()
    #expect(register.pending == 1)
    watch.onUpdate(roomId: "!r", update: .sentEvent(transactionId: "t1", eventId: "$e"))
    #expect(register.pending == 0)
  }

  @Test func aBlockedSendIsToldOnlyForItsRoom() {
    add("t1")
    #expect(!register.hasBlockedSend(in: ["!r"]))
    fail("t1", recoverably: true)
    #expect(register.pending == 0)
    #expect(register.hasBlockedSend(in: ["!r"]))
    #expect(!register.hasBlockedSend(in: ["!other"]))
    register.unblockRecoverable()
    #expect(!register.hasBlockedSend(in: ["!r"]))
  }

  @Test func forgettingTheQueueKeepsTheHolds() {
    _ = register.hold()
    add("t1")
    register.forgetQueue()
    #expect(register.pending == 1)
    #expect(register.active == 1)
  }

  @Test func changesStartWithTheCurrentState() async {
    _ = register.hold()
    var changes = register.changes().makeAsyncIterator()
    #expect(await changes.next() == 1)
  }

  @Test(arguments: [true, false])
  func aRoomThatFailedCountsNothingUntilItIsUnblocked(recoverably: Bool) {
    add("t1")
    add("other", to: "!other")
    fail("t1", recoverably: recoverably)
    add("t2")
    #expect(register.pending == 1)
    register.unblockRecoverable()
    #expect(register.pending == (recoverably ? 3 : 1))
    watch.onUpdate(roomId: "!r", update: .retryEvent(transactionId: "an-upload"))
    #expect(register.pending == 3)
  }

  @Test func deletingTheWedgedEventUnblocksTheRoom() {
    add("t1")
    add("t2")
    fail("t1", recoverably: false)
    watch.onUpdate(roomId: "!r", update: .cancelledLocalEvent(transactionId: "t1"))
    #expect(register.pending == 1)
  }

  @Test func aRetryOfAnUploadIsNotCounted() {
    watch.onUpdate(roomId: "!r", update: .retryEvent(transactionId: "an-upload"))
    #expect(register.pending == 0)
  }

  @Test func aRoomWithAnEventLeftFromBeforeCountsOnceItSends() {
    let replaying = SendQueueWatch(register: register)
    replaying.onUpdate(roomId: "!r", update: .newLocalEvent(transactionId: "old"))
    add("new")
    #expect(register.pending == 0)
    register.unblockRecoverable()
    #expect(register.pending == 0)
    watch.onUpdate(roomId: "!r", update: .sentEvent(transactionId: "old", eventId: "$e"))
    #expect(register.pending == 1)
  }
}
