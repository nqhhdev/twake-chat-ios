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

  @Test func aClockSetBackDoesNotKeepRecording() throws {
    defer { try? FileManager.default.removeItem(at: root) }
    try prepare()
    recording.start(now: now)

    #expect(!recording.isOn(now: now.addingTimeInterval(-1)))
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
