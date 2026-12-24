import Domain
import Testing

struct ReportRepositoryTests {
  @Test func onlyAnUnrecognizedEndpointIsUnsupported() {
    #expect(ReportError(serverCode: "M_UNRECOGNIZED") == .unsupported)
    #expect(ReportError(serverCode: "M_NOT_FOUND") == .requestFailed)
    #expect(ReportError(serverCode: "M_LIMIT_EXCEEDED") == .requestFailed)
    #expect(ReportError(serverCode: "") == .requestFailed)
  }

  @Test func anUnknownAnswerIsNotRemembered() {
    var memory = ReportMemory()
    memory.remember(.supported, .room, account: "@a:example.org")
    memory.remember(.unknown, .room, account: "@a:example.org")
    #expect(memory.support(.room, account: "@a:example.org") == .supported)
  }

  @Test func eachAccountAndKindHasItsOwnAnswer() {
    var memory = ReportMemory()
    memory.remember(.unsupported, .person, account: "@a:example.org")
    #expect(memory.support(.person, account: "@a:example.org") == .unsupported)
    #expect(memory.support(.room, account: "@a:example.org") == .unknown)
    #expect(memory.support(.person, account: "@b:other.org") == .unknown)
  }

  @Test func unfinishedStepsBelongToOneTargetAndOneAccount() {
    var memory = ReportMemory()
    memory.keep([.leave], of: .room("!a"), account: "@a:example.org")
    #expect(memory.remaining(of: .room("!a"), account: "@a:example.org") == [.leave])
    #expect(memory.remaining(of: .room("!b"), account: "@a:example.org").isEmpty)
    #expect(memory.remaining(of: .room("!a"), account: "@b:other.org").isEmpty)
    memory.keep([], of: .room("!a"), account: "@a:example.org")
    #expect(memory.remaining(of: .room("!a"), account: "@a:example.org").isEmpty)
  }

  @Test func forgettingDropsAnswersAndUnfinishedSteps() {
    var memory = ReportMemory()
    memory.remember(.supported, .room, account: "@a:example.org")
    memory.keep([.decline], of: .room("!a"), account: "@a:example.org")
    memory.forget()
    #expect(memory.support(.room, account: "@a:example.org") == .unknown)
    #expect(memory.remaining(of: .room("!a"), account: "@a:example.org").isEmpty)
  }

  @Test func aLoneBlockIsNotKept() {
    var memory = ReportMemory()
    memory.keep([.decline, .block], of: .invitation("!a"), account: "@a:example.org")
    #expect(memory.keptTargets(account: "@a:example.org") == [.invitation("!a")])
    memory.keep([.block], of: .invitation("!a"), account: "@a:example.org")
    #expect(memory.keptTargets(account: "@a:example.org").isEmpty)
  }
}
