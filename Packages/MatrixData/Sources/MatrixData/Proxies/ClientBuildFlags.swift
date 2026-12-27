import Foundation
import MatrixRustSDK

enum ClientRestoreKind: Equatable, Sendable {
  case app
  case notificationExtension
  case decline
}

enum ClientSessionMode: Equatable, Sendable {
  case signIn
  case restore(ClientRestoreKind)
}

struct ClientRequestBounds: Equatable, Sendable {
  var retryLimit: UInt64?
  var timeout: UInt64
  var maxRetryTime: UInt64?
  var readTimeout: UInt64
}

enum SlidingSyncBuildChoice: Equatable, Sendable {
  case discoverNative
  case native
  case none
}

struct ClientBuildFlags: Equatable, Sendable {
  var slidingSync: SlidingSyncBuildChoice
  var memoryConstrained: Bool
  var request: ClientRequestBounds?
}

enum ClientBuildRoute: Equatable, Sendable {
  case signInBuild
  case appRestoreBuild
  case boundedRestoreBuild
  case notificationConstrainedBuild
}

enum ClientBuildFlagsFactory {
  static let notificationRequest = ClientRequestBounds(
    retryLimit: 2, timeout: 10_000, maxRetryTime: 15_000, readTimeout: 10_000)

  static func flags(
    mode: ClientSessionMode, storedIsNative: Bool = true, requestTimeout: Duration? = nil
  ) -> ClientBuildFlags {
    switch mode {
    case .signIn:
      return ClientBuildFlags(
        slidingSync: .discoverNative, memoryConstrained: false,
        request: bounds(nil, timeout: requestTimeout))
    case .restore(let kind):
      let extensionProcess = kind == .notificationExtension
      return ClientBuildFlags(
        slidingSync: storedIsNative ? .native : .none,
        memoryConstrained: extensionProcess,
        request: bounds(kind == .app ? nil : notificationRequest, timeout: requestTimeout))
    }
  }

  private static func bounds(
    _ base: ClientRequestBounds?, timeout: Duration?
  ) -> ClientRequestBounds? {
    guard let timeout else { return base }
    let milliseconds = UInt64(timeout / .milliseconds(1))
    return ClientRequestBounds(
      retryLimit: base?.retryLimit, timeout: milliseconds, maxRetryTime: base?.maxRetryTime,
      readTimeout: milliseconds)
  }

  static func route(lockHolderName: String, signingIn: Bool) -> ClientBuildRoute {
    if signingIn { return .signInBuild }
    if lockHolderName == "nse" { return .notificationConstrainedBuild }
    if lockHolderName == "decline" { return .boundedRestoreBuild }
    return .appRestoreBuild
  }

  static func versionBuilder(_ choice: SlidingSyncBuildChoice) -> SlidingSyncVersionBuilder {
    switch choice {
    case .discoverNative: .discover
    case .native: .stable
    case .none: .none
    }
  }
}
