import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomReadReceiptTests {
  private let date = Date(timeIntervalSince1970: 1_700_000_000)

  private func message(_ id: String) -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: id, senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: date,
          body: .text("hello"))))
  }

  private func viewModel(
    _ repository: FakeTimelineRepository, threadRootId: String? = nil
  ) -> RoomViewModel {
    RoomViewModel(
      roomId: "!room:example.org", roomName: "Team", repository: repository,
      media: FakeMediaRepository(), threadRootId: threadRootId)
  }

  private func marks(_ repository: FakeTimelineRepository) -> Int {
    repository.calls.filter { $0 == .markAsRead }.count
  }

  private func publish(
    _ repository: FakeTimelineRepository, _ ids: [String], on viewModel: RoomViewModel
  )
    async
  {
    let items = ids.map(message)
    repository.publish(items)
    while viewModel.state != .loaded(items) { await Task.yield() }
  }

  @Test func threeArrivalsAtTheBottomMarkReadOnceAfterTheDebounce() async {
    let repository = FakeTimelineRepository()
    let gate = MarkReadGate()
    let viewModel = viewModel(repository)
    viewModel.waitForMarkRead = { _ in await gate.wait() }
    let task = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    await publish(repository, ["$1"], on: viewModel)
    await publish(repository, ["$1", "$2"], on: viewModel)
    await publish(repository, ["$1", "$2", "$3"], on: viewModel)
    gate.release()
    let deadline = ContinuousClock.now + .seconds(2)
    while marks(repository) < 1, ContinuousClock.now < deadline { await Task.yield() }
    #expect(marks(repository) == 1)
    repository.finish()
    await task.value
  }

  @Test func aThreadAtTheBottomMarksReadOnceAfterTheDebounce() async {
    let repository = FakeTimelineRepository()
    let gate = MarkReadGate()
    let viewModel = viewModel(repository, threadRootId: "$root")
    viewModel.waitForMarkRead = { _ in await gate.wait() }
    let task = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    await publish(repository, ["$root"], on: viewModel)
    await publish(repository, ["$root", "$reply"], on: viewModel)
    await publish(repository, ["$root", "$reply", "$later"], on: viewModel)
    gate.release()
    let deadline = ContinuousClock.now + .seconds(2)
    while marks(repository) < 1, ContinuousClock.now < deadline { await Task.yield() }
    #expect(marks(repository) == 1)
    repository.finish()
    await task.value
  }

  @Test func scrolledUpMarksNothingUntilBackAtTheBottom() async {
    let repository = FakeTimelineRepository()
    let gate = MarkReadGate()
    let viewModel = viewModel(repository)
    viewModel.isFollowingLive = false
    viewModel.waitForMarkRead = { _ in await gate.wait() }
    let task = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    await publish(repository, ["$1", "$2", "$3"], on: viewModel)
    gate.release()
    for _ in 0..<40 { await Task.yield() }
    #expect(marks(repository) == 0)
    viewModel.isFollowingLive = true
    gate.release()
    let deadline = ContinuousClock.now + .seconds(2)
    while marks(repository) < 1, ContinuousClock.now < deadline { await Task.yield() }
    #expect(marks(repository) == 1)
    repository.finish()
    await task.value
  }

  @Test func anInactiveChatIsNotMarkedRead() async {
    let repository = FakeTimelineRepository()
    let gate = MarkReadGate()
    let viewModel = viewModel(repository)
    viewModel.isSceneActive = false
    viewModel.waitForMarkRead = { _ in await gate.wait() }
    let task = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    await publish(repository, ["$1", "$2", "$3"], on: viewModel)
    gate.release()
    for _ in 0..<40 { await Task.yield() }
    #expect(marks(repository) == 0)
    repository.finish()
    await task.value
    #expect(marks(repository) == 0)
  }

  @Test func closingAtTheBottomMarksReadOnce() async {
    let repository = FakeTimelineRepository()
    let viewModel = viewModel(repository)
    viewModel.markReadDelay = .seconds(30)
    let task = Task { await viewModel.start() }
    while !repository.calls.contains(.open) { await Task.yield() }
    await publish(repository, ["$1"], on: viewModel)
    #expect(marks(repository) == 0)
    repository.finish()
    await task.value
    #expect(marks(repository) == 1)
  }
}

private final class MarkReadGate: @unchecked Sendable {
  private let lock = NSLock()
  private var released = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      self.lock.lock()
      if self.released {
        self.lock.unlock()
        continuation.resume()
      } else {
        self.waiters.append(continuation)
        self.lock.unlock()
      }
    }
  }

  func release() {
    lock.lock()
    released = true
    let pending = waiters
    waiters = []
    lock.unlock()
    for waiter in pending { waiter.resume() }
  }
}
