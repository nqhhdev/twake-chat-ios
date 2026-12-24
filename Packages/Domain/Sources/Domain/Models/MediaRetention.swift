public enum MediaRetention: Int, Sendable, Equatable, CaseIterable {
  case week = 7
  case month = 30
  case quarter = 90
  case forever = 0

  public static let standard = MediaRetention.month

  public var days: Int? { self == .forever ? nil : rawValue }
}
