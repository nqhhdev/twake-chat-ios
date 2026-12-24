public struct UnsentWork: Sendable, Equatable {
  public let messages: Int
  public let drafts: Int

  public init(messages: Int = 0, drafts: Int = 0) {
    self.messages = messages
    self.drafts = drafts
  }

  public var isEmpty: Bool { messages == 0 && drafts == 0 }
}
