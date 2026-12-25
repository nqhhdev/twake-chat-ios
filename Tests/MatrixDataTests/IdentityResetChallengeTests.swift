import Testing

@testable import MatrixData

struct IdentityResetChallengeTests {
  private func opened(_ request: IdentityResetChallenge.Request) -> IdentityResetChallenge {
    var challenge = IdentityResetChallenge()
    challenge.open(request)
    return challenge
  }

  @Test func webApprovalAnswersWithTheSessionOfTheResetRequest() {
    let challenge = opened(.webApproval(session: "reset-session"))
    #expect(challenge.answer(password: nil) == .webApproval(session: "reset-session"))
  }

  @Test func passwordAnswersWithTheSessionOfTheResetRequest() {
    let challenge = opened(.password(session: "reset-session"))
    #expect(
      challenge.answer(password: "secret") == .password("secret", session: "reset-session"))
  }

  @Test func anAnswerOfTheOtherKindIsRefused() {
    #expect(opened(.password(session: "reset-session")).answer(password: nil) == nil)
    #expect(opened(.webApproval(session: "reset-session")).answer(password: "secret") == nil)
  }

  @Test func aCancelledResetLeavesNoSession() {
    var challenge = opened(.webApproval(session: "cancelled-session"))
    challenge.close()
    #expect(challenge.answer(password: nil) == nil)
    #expect(challenge.answer(password: "secret") == nil)
  }

  @Test func aRepeatedResetUsesOnlyItsOwnSession() {
    var challenge = opened(.password(session: "first-session"))
    challenge.close()
    challenge.open(.webApproval(session: "second-session"))
    #expect(challenge.answer(password: nil) == .webApproval(session: "second-session"))
    #expect(challenge.answer(password: "secret") == nil)
  }
}
