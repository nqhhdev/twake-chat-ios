import MatrixRustSDK
import Testing
import os

@testable import MatrixData

struct QueuedUploadWatchTests {
  private let reported = OSAllocatedUnfairLock<[Double]>(initialState: [])

  private func watching() -> QueuedUploadWatch {
    let watch = QueuedUploadWatch { fraction in reported.withLock { $0.append(fraction) } }
    watch.replayEnded(holding: nil)
    return watch
  }

  private func upload(_ transactionId: String, _ current: UInt64) -> RoomSendQueueUpdate {
    .mediaUpload(
      relatedTo: transactionId, file: nil, index: 0,
      progress: AbstractProgress(current: current, total: 4))
  }

  private var fractions: [Double] { reported.withLock { $0 } }

  @Test func reportsTheUploadOfTheSendQueuedWhileWatching() {
    let watch = watching()
    watch.onUpdate(update: .newLocalEvent(transactionId: "text"))
    watch.onUpdate(update: .newLocalEvent(transactionId: "video"))
    watch.onUpdate(update: upload("video", 1))
    watch.onUpdate(update: upload("video", 4))
    #expect(fractions == [0.25, 1])
  }

  @Test func anEarlierUploadIsNotCounted() {
    let watch = QueuedUploadWatch { fraction in reported.withLock { $0.append(fraction) } }
    watch.onUpdate(update: .newLocalEvent(transactionId: "earlier"))
    watch.replayEnded(holding: nil)
    watch.onUpdate(update: upload("earlier", 2))
    #expect(fractions.isEmpty)
  }

  @Test func aSentTextDoesNotStopTheWatchButTheSentUploadDoes() {
    let watch = watching()
    watch.onUpdate(update: .newLocalEvent(transactionId: "text"))
    watch.onUpdate(update: .newLocalEvent(transactionId: "video"))
    watch.onUpdate(update: upload("video", 2))
    watch.onUpdate(update: .sentEvent(transactionId: "text", eventId: "$1"))
    #expect(!watch.isStopped)
    watch.onUpdate(update: .sentEvent(transactionId: "video", eventId: "$2"))
    #expect(watch.isStopped)
    watch.onUpdate(update: upload("video", 3))
    #expect(fractions == [0.5])
  }

  @Test func aDeletedUploadStopsTheWatch() {
    let watch = watching()
    watch.onUpdate(update: .newLocalEvent(transactionId: "video"))
    watch.onUpdate(update: upload("video", 2))
    watch.onUpdate(update: .cancelledLocalEvent(transactionId: "video"))
    #expect(watch.isStopped)
  }
}
