import DomainTestSupport
import Foundation
import Testing
import os

@testable import MatrixData

private final class SentLog: Sendable {
  private let sent = OSAllocatedUnfairLock<[String]>(initialState: [])

  var messages: [String] { sent.withLock { $0 } }
  func record(_ message: String) { sent.withLock { $0.append(message) } }
}

private final class FakeHandle: WidgetHandle {
  private let inbox = AsyncStream<String>.makeStream()
  private let log: SentLog

  init(log: SentLog) {
    self.log = log
  }

  func recv() async -> String? {
    var iterator = inbox.stream.makeAsyncIterator()
    return await iterator.next()
  }

  func send(msg: String) -> Bool {
    log.record(msg)
    inbox.continuation.yield("answer")
    return true
  }
}

private final class WeakHandle {
  weak var value: FakeHandle?
}

struct WidgetPipeTests {
  private let log = SentLog()
  private let handle = WeakHandle()

  private func pipe() -> WidgetPipe {
    let fake = FakeHandle(log: log)
    handle.value = fake
    return WidgetPipe(widgetId: "widget", handle: fake)
  }

  @Test func closingDuringAReceiveReleasesTheHandle() async {
    let pipe = pipe()
    let reading = Task { await pipe.receive() }
    await waitUntil { pipe.isReceiving }

    pipe.close()

    let answer = await waitForValue { await reading.value }
    #expect(answer == .some(nil))
    await waitUntil { handle.value == nil }
    #expect(log.messages.last?.contains(#""action":"get_openid""#) == true)
    #expect(log.messages.last?.contains(#""widgetId":"widget""#) == true)
  }

  @Test func closingWithNoReaderReleasesTheHandleAtOnce() async {
    let pipe = pipe()

    pipe.close()
    pipe.close()
    pipe.send("late")

    await waitUntil { handle.value == nil }
    #expect(log.messages.count == 1)
    #expect(await pipe.receive() == nil)
  }
}
