import Domain

extension RoomViewModel {
  /// A request from the other person of this direct chat; requests from anyone else never show here.
  var verificationPrompt: PersonVerificationRequest? {
    guard isDirect, threadRootId == nil, let personVerification else { return nil }
    return personVerification.personRequests.first { request in
      members.contains { $0.id == request.userId && !$0.isOwn }
    }
  }

  var verificationWork: [String] {
    (personVerification?.personRequests.map(\.flowId) ?? []) + identityWarnings.map(\.userId)
      + [String(isDirect)]
  }

  /// `nil` while this session cannot verify anyone.
  func verifyAction(for warning: IdentityWarning) -> (@MainActor () -> Void)? {
    guard let personVerification, personVerification.state == .verified else { return nil }
    return { Task { await personVerification.verify(userId: warning.userId) } }
  }

  func prepareVerification() async {
    guard let personVerification else { return }
    await personVerification.refreshState()
    if !personVerification.personRequests.isEmpty { _ = await roomMembers() }
  }
}
