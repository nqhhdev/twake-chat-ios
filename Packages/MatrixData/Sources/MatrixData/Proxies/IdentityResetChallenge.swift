struct IdentityResetChallenge {
  enum Request: Equatable {
    case password(session: String)
    case webApproval(session: String)
  }

  enum Answer: Equatable {
    case password(String, session: String)
    case webApproval(session: String)
  }

  private var request: Request?

  mutating func open(_ request: Request) {
    self.request = request
  }

  mutating func close() {
    request = nil
  }

  func answer(password: String?) -> Answer? {
    switch (request, password) {
    case (.password(let session)?, let password?): .password(password, session: session)
    case (.webApproval(let session)?, nil): .webApproval(session: session)
    default: nil
    }
  }
}
