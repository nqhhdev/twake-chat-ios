import Foundation
import Testing

@testable import AppShared

struct LogRecordingTests {
  private let root = FileManager.default.temporaryDirectory.appending(
    path: "log-recording-\(UUID().uuidString)", directoryHint: .isDirectory)
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private var recording: LogRecording { LogRecording(containerURL: root) }

  private func prepare() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  private func writeLog() throws {
    try Data("line".utf8).write(to: recording.logs.directory.appending(path: "app.log"))
  }

  private var hasFolder: Bool {
    FileManager.default.fileExists(atPath: recording.logs.directory.path(percentEncoded: false))
  }

  @Test func recordingIsOffByDefaultAndMakesNoFolder() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()

    recording.expire(now: now)

    #expect(!recording.isOn(now: now))
    #expect(!hasFolder)
  }

  @Test func recordingEndsAfterADayAndTheFilesAreDeleted() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    recording.start(now: now)
    try writeLog()
    let almost = now.addingTimeInterval(LogRecording.duration - 1)

    recording.expire(now: almost)
    #expect(recording.isOn(now: almost))
    #expect(recording.logs.files().map(\.name) == ["app.log"])

    recording.expire(now: now.addingTimeInterval(LogRecording.duration))
    #expect(!hasFolder)
    #expect(!recording.isOn(now: now))
  }

  @Test func aClockSetBackEndsTheRecording() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    recording.start(now: now)
    let hour: TimeInterval = 60 * 60

    #expect(recording.isOn(now: now.addingTimeInterval(23 * hour)))
    #expect(!recording.isOn(now: now.addingTimeInterval(hour)))
    #expect(!recording.isOn(now: now.addingTimeInterval(23 * hour)))
  }

  @Test func aClockBeforeTheStartEndsTheRecording() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    recording.start(now: now)

    #expect(!recording.isOn(now: now.addingTimeInterval(-1)))
  }

  @Test func aMarkerThatCannotBeReadRecordsNothingAndIsKept() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    try FileManager.default.createDirectory(at: recording.marker, withIntermediateDirectories: true)
    #expect(recording.logs.prepare())
    try writeLog()

    recording.expire(now: now)

    #expect(recording.check(now: now) == .unreadable)
    #expect(!recording.isOn(now: now))
    #expect(FileManager.default.fileExists(atPath: recording.marker.path(percentEncoded: false)))
    #expect(hasFolder)
  }

  @Test func theTimerEndsTheRecordingAtItsEnd() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    recording.start(now: now)
    try writeLog()
    let clock = JumpingClock(start: now)
    let timer = LogRecordingTimer(recording: recording, clock: clock, now: { clock.date })

    await timer.refresh()
    await timer.waiting?.value

    #expect(clock.slept == [.seconds(LogRecording.duration)])
    #expect(!hasFolder)
    #expect(await timer.waiting == nil)
  }

  @Test func theTimerDoesNothingWhileNotRecording() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    let clock = JumpingClock(start: now)
    let timer = LogRecordingTimer(recording: recording, clock: clock, now: { clock.date })

    await timer.refresh()

    #expect(await timer.waiting == nil)
    #expect(clock.slept.isEmpty)
  }

  @Test func switchingOffDeletesTheFiles() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    recording.start(now: now)
    try writeLog()

    recording.stop()

    #expect(!recording.isOn(now: now))
    #expect(!hasFolder)
  }
}

private final class JumpingClock: Clock, @unchecked Sendable {
  private let lock = NSLock()
  private let start: Date
  private var durations: [Duration] = []

  init(start: Date) { self.start = start }

  var slept: [Duration] { lock.withLock { durations } }

  var date: Date {
    start.addingTimeInterval(slept.reduce(0) { $0 + TimeInterval($1.components.seconds) })
  }

  var now: ContinuousClock.Instant { ContinuousClock().now }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
    let left = now.duration(to: deadline)
    let rounded = Duration.seconds((left / .seconds(1)).rounded())
    lock.withLock { durations.append(rounded) }
  }
}
