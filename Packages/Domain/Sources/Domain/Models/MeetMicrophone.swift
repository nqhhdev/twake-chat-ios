public enum MeetMicrophone {
  public enum Capture: Sendable, CaseIterable {
    case none
    case active
    case muted
  }

  public static func showsMuted(isMeetCall: Bool, isMutedBySystem: Bool, capture: Capture) -> Bool {
    isMeetCall && isMutedBySystem && capture == .muted
  }
}
