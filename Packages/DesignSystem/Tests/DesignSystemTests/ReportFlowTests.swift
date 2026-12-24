import Testing

@testable import DesignSystem

@MainActor
struct ReportFlowTests {
  @MainActor
  private final class Log {
    var calls: [String] = []
    var outcome = ReportOutcome.sent
    var failing: Set<String> = []
    var kept: [ReportStepKind] = []
    let confirmation = ReportConfirmation()

    func step(_ kind: ReportStepKind) -> ReportStep {
      ReportStep(kind) {
        self.calls.append("\(kind)")
        return !self.failing.contains("\(kind)")
      }
    }

    func flow(
      steps: [ReportStep] = [], choices: [ReportChoice] = [], resuming: [ReportStepKind] = []
    ) -> ReportFlow {
      ReportFlow(
        title: "Report", steps: steps, choices: choices, resuming: resuming,
        confirmation: confirmation, keep: { self.kept = $0 },
        send: { reason in
          self.calls.append("report \(reason)")
          return self.outcome
        })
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

  @Test func aResumedFlowOffersOnlyWhatIsLeft() async {
    let log = Log()
    let flow = log.flow(
      steps: [log.step(.decline)],
      choices: [ReportChoice("Block", isOn: false, step: log.step(.block))], resuming: [.block])
    #expect(flow.isSent)
    #expect(flow.choices.first?.isOn == true)
    await flow.submit()
    #expect(log.calls == ["block"])
    #expect(log.kept.isEmpty)
  }

  @Test func keepsTheStepsLeftUntilGivenUp() async {
    let log = Log()
    log.failing = ["decline"]
    let flow = log.flow(steps: [log.step(.decline)])
    await flow.submit()
    #expect(log.kept == [.decline])
    #expect(flow.giveUpTitle != nil)
    await flow.giveUp()
    #expect(log.kept.isEmpty)
  }

  @Test func theButtonSaysWhatHappens() {
    let log = Log()
    let room = log.flow(choices: [ReportChoice("Leave", isOn: true, step: log.step(.leave))])
    let invitation = log.flow(steps: [log.step(.decline)])
    #expect(room.actionTitle == "Report and leave")
    #expect(invitation.actionTitle == "Report and decline")
    let blocking = log.flow(
      steps: [log.step(.decline)],
      choices: [ReportChoice("Block", isOn: true, step: log.step(.block))])
    #expect(blocking.actionTitle == "Report, decline and block")
    room.choices[0].isOn = false
    #expect(room.actionTitle == "Report")
  }

  @Test func onlyALeftChatLeavesAConfirmationBehind() async {
    let log = Log()
    await log.flow().submit()
    #expect(!log.confirmation.isPending)
    await log.flow(choices: [ReportChoice("Leave", isOn: true, step: log.step(.leave))]).submit()
    #expect(log.confirmation.isPending)
  }
}
