import AppShared
import Foundation
import Testing

@testable import MatrixData

struct LogFileConfigurationTests {
  @Test(arguments: [false, true])
  func thereIsNoLogFileUntilTheUserRecords(lightweight: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "log-configuration-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let recording = LogRecording(containerURL: root)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    let off = MatrixPlatform.fileConfiguration(
      lightweight: lightweight, recording: recording, now: now)
    #expect(off == nil)
    #expect(
      !FileManager.default.fileExists(atPath: recording.logs.directory.path(percentEncoded: false)))

    recording.start(now: now)
    let on = MatrixPlatform.fileConfiguration(
      lightweight: lightweight, recording: recording, now: now)
    #expect(on != nil)

    let expired = MatrixPlatform.fileConfiguration(
      lightweight: lightweight, recording: recording,
      now: now.addingTimeInterval(LogRecording.duration))
    #expect(expired == nil)
  }
}
