import Domain
import Foundation
import Testing

@testable import Settings

@MainActor
struct ReportProblemViewModelTests {
  private actor Reporter: ProblemReporting {
    private(set) var made: [String] = []
    private(set) var discards = 0
    var fails = false

    private var isRecording = false
    private var hasLogs = true

    func fail() { fails = true }

    func removeLogs() { hasLogs = false }

    func recordingState() -> LogRecordingState {
      LogRecordingState(isOn: isRecording, needsRelaunch: isRecording)
    }

    func setRecording(_ isOn: Bool) -> LogRecordingState {
      isRecording = isOn
      return recordingState()
    }

    func logFiles() -> [ProblemLogFile] {
      hasLogs ? [ProblemLogFile(name: "app.log", size: 4)] : []
    }

    func makeReport(description: String, includeLogs: Bool) throws -> URL {
      if fails { throw CocoaError(.fileWriteOutOfSpace) }
      made.append("\(description) \(includeLogs)")
      return URL(filePath: "/tmp/report.zip")
    }

    func discardReport() { discards += 1 }
  }

  @Test func theReportIsBuiltWithTheDescriptionAndDiscardedWhenTheShareSheetCloses() async {
    let reporter = Reporter()
    let model = ReportProblemViewModel(reporter: reporter)
    await model.load()
    #expect(model.files.map(\.name) == ["app.log"])
    #expect(model.includesLogs)
    model.text = "broken"

    await model.share()

    #expect(model.archive?.url.lastPathComponent == "report.zip")
    #expect(await reporter.made == ["broken true"])
    await model.discard()
    #expect(model.archive == nil)
    #expect(await reporter.discards == 1)
  }

  @Test func aReportWithoutLogsIsBuiltAndRecordingCanBeTurnedOn() async {
    let reporter = Reporter()
    await reporter.removeLogs()
    let model = ReportProblemViewModel(reporter: reporter)
    await model.load()
    #expect(model.files.isEmpty)
    #expect(!model.recording.isOn)

    await model.share()
    #expect(await reporter.made == [" false"])

    await model.setRecording(true)
    #expect(model.recording == LogRecordingState(isOn: true, needsRelaunch: true))
  }

  @Test func cancellingWhileTheReportIsPreparedRemovesIt() async {
    let reporter = SlowReporter()
    let model = ReportProblemViewModel(reporter: reporter)
    let sharing = Task { await model.share() }
    await reporter.started()

    await model.discard()
    await sharing.value

    #expect(model.archive == nil)
    #expect(model.errorMessage == nil)
    #expect(await reporter.discards == 2)
  }

  private actor SlowReporter: ProblemReporting {
    private(set) var discards = 0
    private var isStarted = false
    private var waiter: CheckedContinuation<Void, Never>?
    private let gate = AsyncStream<Void>.makeStream()

    func started() async {
      if !isStarted { await withCheckedContinuation { waiter = $0 } }
    }

    func recordingState() -> LogRecordingState { LogRecordingState() }
    func setRecording(_ isOn: Bool) -> LogRecordingState { LogRecordingState() }
    func logFiles() -> [ProblemLogFile] { [] }

    func makeReport(description: String, includeLogs: Bool) async throws -> URL {
      isStarted = true
      waiter?.resume()
      for await _ in gate.stream {}
      return URL(filePath: "/tmp/report.zip")
    }

    func discardReport() { discards += 1 }
  }

  @Test func aReportThatCannotBeBuiltSaysSo() async {
    let reporter = Reporter()
    await reporter.fail()
    let model = ReportProblemViewModel(reporter: reporter)

    await model.share()

    #expect(model.archive == nil)
    #expect(model.errorMessage != nil)
  }
}
