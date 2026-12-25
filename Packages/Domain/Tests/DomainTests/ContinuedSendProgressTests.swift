import Foundation
import Testing

@testable import Domain

struct ContinuedSendProgressTests {
  private let big = ContinuedSendProgress.minimumBytes

  @Test func onlyABigSendStartsTheSystemTask() {
    #expect(ContinuedSendProgress.isBig(bytes: big))
    #expect(!ContinuedSendProgress.isBig(bytes: big - 1))
    #expect(!ContinuedSendProgress.isBig(bytes: nil))
  }

  @Test func compressionIsTheFirstPartAndUploadTheRest() {
    var progress = ContinuedSendProgress()
    let send = progress.add(bytes: big)
    #expect(progress.completed == 0)
    progress.compressed(send, 0.5)
    #expect(progress.completed == 150)
    progress.uploaded(send, 0)
    #expect(progress.completed == 150)
    progress.uploaded(send, 0.5)
    #expect(progress.completed == 650)
    progress.uploaded(send, 1)
    #expect(progress.completed == ContinuedSendProgress.units)
  }

  @Test func sendsCountByTheirSize() {
    var progress = ContinuedSendProgress()
    let small = progress.add(bytes: big)
    _ = progress.add(bytes: big * 3)
    progress.uploaded(small, 1)
    #expect(progress.completed == 250)
  }

  @Test func theSystemNeverSeesItGoBack() {
    var progress = ContinuedSendProgress()
    let first = progress.add(bytes: big)
    progress.uploaded(first, 1)
    _ = progress.add(bytes: big)
    #expect(progress.completed == ContinuedSendProgress.units)
  }

  @Test func aSendThatIsNotMadeLeavesTheTotal() {
    var progress = ContinuedSendProgress()
    let refused = progress.add(bytes: big)
    let kept = progress.add(bytes: big)
    progress.remove(refused)
    progress.uploaded(kept, 0.5)
    #expect(progress.completed == 650)
  }

  @Test func fractionsOutOfRangeAreBounded() {
    var progress = ContinuedSendProgress()
    let send = progress.add(bytes: big)
    progress.compressed(send, 4)
    #expect(progress.completed == 300)
    progress.uploaded(send, 4)
    #expect(progress.completed == ContinuedSendProgress.units)
  }
}
