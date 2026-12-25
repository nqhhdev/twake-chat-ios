public enum EditedMessage: Equatable, Sendable {
  case text(String)
  case emote(String)
  case caption(String?)
}
