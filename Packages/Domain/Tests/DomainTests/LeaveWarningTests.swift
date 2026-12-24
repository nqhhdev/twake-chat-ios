import Foundation
import Testing

@testable import Domain

private struct StubCheck: LeaveCheckRepository {
  var standings: [String: LeaveStanding] = [:]
  var unsent: [String: LeaveUnsent] = [:]
  var scheduled = 0
  var hangs: [LeaveRead] = []

  func leaveStanding(roomId: String) async -> LeaveStanding? {
    await hang(.standing)
    return standings[roomId]
  }

  func unsentInRooms(_ roomIds: [String]) async -> [String: LeaveUnsent]? {
    await hang(.unsent)
    return unsent
  }

  func scheduledCounts(in roomIds: [String]) async -> [String: Int]? {
    await hang(.scheduled)
    return Dictionary(uniqueKeysWithValues: roomIds.map { ($0, scheduled) })
  }

  private func hang(_ read: LeaveRead) async {
    guard hangs.contains(read) else { return }
    await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
  }
}

struct LeaveStandingTests {
  private let infinite = Int64.max

  private func standing(
    own: Int64, others: [Int64], invited: [Int64] = [], canChangeRoles: Bool = true,
    isDirect: Bool = false
  ) -> LeaveStanding? {
    let seats =
      [LeaveSeat(isOwn: true, isJoined: true, powerLevel: own)]
      + others.map { LeaveSeat(isOwn: false, isJoined: true, powerLevel: $0) }
      + invited.map { LeaveSeat(isOwn: false, isJoined: false, powerLevel: $0) }
    return LeaveStanding.of(
      seats: seats, joinedCount: 1 + others.count, canChangeRoles: canChangeRoles,
      isDirect: isDirect, needsInvitation: false)
  }

  @Test func theOnlyAdministratorIsTheLastOwner() {
    #expect(standing(own: 100, others: [50, 0])?.isLastOwner == true)
  }

  @Test func aSecondOwnerCovers() {
    #expect(standing(own: 100, others: [100])?.isLastOwner == false)
  }

  @Test func anInvitedOwnerDoesNotCount() {
    #expect(standing(own: 100, others: [0], invited: [100])?.isLastOwner == true)
  }

  @Test func aVersionTwelveCreatorIsAnOwner() {
    #expect(standing(own: infinite, others: [50])?.isLastOwner == true)
    #expect(standing(own: infinite, others: [100])?.isLastOwner == false)
    #expect(standing(own: 100, others: [infinite])?.isLastOwner == false)
  }

  @Test func someoneWhoCannotChangeRolesIsNoOwner() {
    #expect(standing(own: 0, others: [0], canChangeRoles: false)?.isLastOwner == false)
  }

  @Test func aloneHasNoOwnerWarning() {
    let found = standing(own: 100, others: [], invited: [0])
    #expect(found?.isAlone == true)
    #expect(found?.isLastOwner == false)
  }

  @Test func aDirectChatHasNoOwnerWarning() {
    #expect(standing(own: 100, others: [0], isDirect: true)?.isLastOwner == false)
  }

  @Test func missingMembersAreNotGuessed() {
    let own = LeaveSeat(isOwn: true, isJoined: true, powerLevel: 100)
    #expect(
      LeaveStanding.of(
        seats: [own], joinedCount: 3, canChangeRoles: true, isDirect: false,
        needsInvitation: false) == nil)
  }
}

struct LeaveCheckTests {
  private let room = LeaveCandidate(id: "!a", name: "Team")

  @Test func theLastOwnerIsToldAndCanChooseAnother() async {
    let check = StubCheck(
      standings: ["!a": LeaveStanding(isLastOwner: true, needsInvitation: true)])
    let warning = await LeaveCheck.warning(for: [room], in: check)
    #expect(
      warning.lines == [
        "You will no longer receive its messages.",
        "You are the only owner. Once you leave, nobody else can manage roles.",
        "You cannot come back without an invitation.",
      ])
    #expect(warning.canChooseOwner)
  }

  @Test func aDirectChatAsksForTheOtherPerson() async {
    let check = StubCheck(
      standings: ["!a": LeaveStanding(isDirect: true, needsInvitation: true)])
    let warning = await LeaveCheck.warning(for: [room], in: check)
    #expect(warning.lines.last == "To come back, the other person has to invite you.")
  }

  @Test func unsentWorkIsNamed() async {
    let check = StubCheck(
      standings: ["!a": LeaveStanding()],
      unsent: ["!a": LeaveUnsent(messages: 2, hasVoiceNote: true)], scheduled: 3)
    let warning = await LeaveCheck.warning(for: [room], in: check)
    #expect(warning.lines.count == 4)
    #expect(warning.lines[1].contains("2"))
    #expect(warning.lines[2] == "Your recorded voice message will be deleted.")
    #expect(warning.lines[3].contains("3"))
  }

  @Test func unknownMembersClaimNothing() async {
    let warning = await LeaveCheck.warning(for: [room], in: StubCheck())
    #expect(
      warning.lines == [
        "You will no longer receive its messages.",
        "Could not check who else can manage this chat.",
      ])
    #expect(!warning.canChooseOwner)
  }

  @Test func aCheckThatNeverAnswersDoesNotBlockLeaving() async {
    let check = StubCheck(hangs: [.standing, .unsent, .scheduled])
    let warning = await LeaveCheck.warning(for: [room], in: check) { _ in }
    #expect(
      warning.lines == [
        "You will no longer receive its messages.",
        "Could not check who else can manage this chat.",
        "Could not check for unsent messages.",
      ])
  }

  @Test func oneSlowReadLosesOnlyItsOwnFacts() async {
    let check = StubCheck(
      standings: ["!a": LeaveStanding(isAlone: true)],
      unsent: ["!a": LeaveUnsent(messages: 1)], hangs: [.scheduled])
    let warning = await LeaveCheck.warning(for: [room], in: check) { read in
      guard read != .scheduled else { return }
      await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
    }
    #expect(warning.lines.contains("You are the only one here."))
    #expect(warning.lines.contains { $0.contains("1") })
    #expect(warning.lines.last == "Could not check for unsent messages.")
  }

  @Test func changesAreNotCalledMessages() async {
    let check = StubCheck(
      standings: ["!a": LeaveStanding()], unsent: ["!a": LeaveUnsent(changes: 1)])
    let warning = await LeaveCheck.warning(for: [room], in: check)
    #expect(warning.lines.count == 2)
    #expect(warning.lines.last?.contains("change") == true)
  }

  @Test func aChangeThatStaysIsNotPromisedAway() async {
    let honest = "Some changes may still be sent if you come back."
    let staying = StubCheck(
      standings: ["!a": LeaveStanding()], unsent: ["!a": LeaveUnsent(lastingChanges: 1)])
    let removable = StubCheck(
      standings: ["!a": LeaveStanding()], unsent: ["!a": LeaveUnsent(messages: 1, changes: 1)])
    let kept = await LeaveCheck.warning(for: [room], in: staying)
    let dropped = await LeaveCheck.warning(for: [room], in: removable)
    #expect(kept.lines == ["You will no longer receive its messages.", honest])
    #expect(!dropped.lines.contains(honest))
  }

  @Test func severalChatsAreSummedUp() async {
    let check = StubCheck(
      standings: [
        "!a": LeaveStanding(isLastOwner: true),
        "!b": LeaveStanding(isAlone: true, needsInvitation: true),
      ],
      unsent: ["!a": LeaveUnsent(messages: 1), "!b": LeaveUnsent(messages: 2)])
    let warning = await LeaveCheck.warning(
      for: [room, LeaveCandidate(id: "!b", name: "Notes"), LeaveCandidate(id: "!c", name: "C")],
      in: check)
    #expect(warning.lines.contains("You are the only owner of Team."))
    #expect(warning.lines.contains("You are the only one in Notes."))
    #expect(warning.lines.contains { $0.contains("3") })
    #expect(warning.lines.last?.contains("1") == true)
    #expect(!warning.canChooseOwner)
  }
}
