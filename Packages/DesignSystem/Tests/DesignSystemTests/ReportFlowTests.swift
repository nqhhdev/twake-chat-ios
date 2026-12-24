import Testing

@testable import DesignSystem

@MainActor
struct ReportFlowTests {
  @MainActor
  private final class Log {
    var calls: [String] = []
    var outcome = ReportOutcome.sent
    var failing: Set<String> = []

    func step(_ kind: ReportStepKind) -> ReportStep {
      ReportStep(kind) {
        self.calls.append("\(kind)")
        return !self.failing.contains("\(kind)")
      }
    }

    func flow(steps: [ReportStep] = [], choices: [ReportChoice] = []) -> ReportFlow {
      ReportFlow(title: "Report", steps: steps, choices: choices) { reason in
        self.calls.append("report \(reason)")
        return self.outcome
      }
    }
  }

  @Test func reportsBeforeTheStepsInOrder() async {
    let log = Log()
    let flow = log.flow(
      steps: [log.step(.decline)],
      choices: [ReportChoice("Block", isOn: true, step: log.step(.block))])
    flow.reason = "  spam \n"
    await flow.submit()
    #expect(log.calls == ["report spam", "decline", "block"])
    #expect(flow.isDone)
    #expect(flow.errorMessage == nil)
  }

  @Test func aChoiceThatIsOffIsNotDone() async {
    let log = Log()
    let flow = log.flow(
      steps: [log.step(.decline)],
      choices: [ReportChoice("Block", isOn: false, step: log.step(.block))])
    await flow.submit()
    #expect(log.calls == ["report ", "decline"])
  }

  @Test func aFailedReportDoesNothingElseAndKeepsTheText() async {
    let log = Log()
    log.outcome = .failed
    let flow = log.flow(choices: [ReportChoice("Leave", isOn: true, step: log.step(.leave))])
    flow.reason = "spam"
    await flow.submit()
    #expect(log.calls == ["report spam"])
    #expect(flow.reason == "spam")
    #expect(flow.choices.first?.isOn == true)
    #expect(!flow.isSent)
    #expect(flow.errorMessage != nil)
  }

  @Test func aFailedStepIsRetriedWithoutASecondReport() async {
    let log = Log()
    log.failing = ["leave"]
    let flow = log.flow(choices: [ReportChoice("Leave", isOn: true, step: log.step(.leave))])
    await flow.submit()
    #expect(flow.isSent)
    #expect(!flow.isDone)
    #expect(flow.errorMessage != nil)
    log.failing = []
    await flow.submit()
    #expect(log.calls == ["report ", "leave", "leave"])
    #expect(flow.isDone)
  }

  @Test func aRetryDoesNotRepeatAStepThatWorked() async {
    let log = Log()
    log.failing = ["block"]
    let flow = log.flow(
      steps: [log.step(.decline)],
      choices: [ReportChoice("Block", isOn: true, step: log.step(.block))])
    await flow.submit()
    log.failing = []
    await flow.submit()
    #expect(log.calls == ["report ", "decline", "block", "block"])
  }

  @Test func anUnsupportedReportCannotBeSentAgain() async {
    let log = Log()
    log.outcome = .unsupported
    let flow = log.flow()
    await flow.submit()
    await flow.submit()
    #expect(log.calls == ["report "])
    #expect(flow.isUnsupported)
  }
}
