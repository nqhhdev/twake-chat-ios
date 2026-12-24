public struct UnsentWork: Sendable, Equatable {
  public let messages: Int
  public let drafts: Int
  public let sending: Int

  public init(messages: Int = 0, drafts: Int = 0, sending: Int = 0) {
    self.messages = messages
    self.drafts = drafts
    self.sending = sending
  }

  public var isEmpty: Bool { messages == 0 && drafts == 0 && sending == 0 }
}
