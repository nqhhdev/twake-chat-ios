public enum CallColorScheme: Sendable, Equatable {
  case light
  case dark
}

public enum CallTextSize: Sendable, CaseIterable {
  case xSmall
  case small
  case medium
  case large
  case xLarge
  case xxLarge
  case xxxLarge
  case accessibility1
  case accessibility2
  case accessibility3
  case accessibility4
  case accessibility5

  public var fontScale: Double {
    switch self {
    case .xSmall: 0.85
    case .small: 0.9
    case .medium: 0.95
    case .large: 1
    case .xLarge: 1.1
    case .xxLarge: 1.2
    case .xxxLarge: 1.35
    case .accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5: 1.5
    }
  }
}

public struct CallPresentation: Sendable, Equatable {
  public let colorScheme: CallColorScheme
  public let fontScale: Double
  public let skipLobby: Bool?
  public let isVoice: Bool

  public init(
    colorScheme: CallColorScheme = .dark, fontScale: Double = 1, skipLobby: Bool? = nil,
    isVoice: Bool = false
  ) {
    self.colorScheme = colorScheme
    self.fontScale = fontScale
    self.skipLobby = skipLobby
    self.isVoice = isVoice
  }
}
