public enum SendFailure: Sendable, Equatable {
  case network
  case identityChanged([String])
  case insecureDevices([String: [String]])
  case verifyThisDevice
  case sessionExpired
  case invalidMedia
  case tooLong
  case server(String)
}

public enum SendResolution: Sendable, Equatable {
  case withdrawVerification(userIds: [String])
  case trustDevices([String: [String]])
}
