import Foundation
import MatrixRustSDK

enum ClientRestoreKind: Equatable, Sendable {
  case app
  case notificationExtension
}

enum ClientSessionMode: Equatable, Sendable {
  case signIn
  case restore(ClientRestoreKind)
}

struct ClientRequestBounds: Equatable, Sendable {
  var retryLimit: UInt64
  var timeout: UInt64
  var maxRetryTime: UInt64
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
  var lightweightRuntime: Bool
  var request: ClientRequestBounds?
}

enum ClientBuildRoute: Equatable, Sendable {
  case signInBuild
  case appRestoreBuild
  case notificationConstrainedBuild
}

enum ClientBuildFlagsFactory {
  static let notificationRequest = ClientRequestBounds(
    retryLimit: 2, timeout: 10_000, maxRetryTime: 15_000, readTimeout: 10_000)

  static func flags(mode: ClientSessionMode, storedIsNative: Bool = true) -> ClientBuildFlags {
    switch mode {
    case .signIn:
      return ClientBuildFlags(
        slidingSync: .discoverNative, memoryConstrained: false, lightweightRuntime: false,
        request: nil)
    case .restore(let kind):
      let extensionProcess = kind == .notificationExtension
      return ClientBuildFlags(
        slidingSync: storedIsNative ? .native : .none,
        memoryConstrained: extensionProcess,
        lightweightRuntime: extensionProcess && NotificationProcess.lightweightRuntime,
        request: extensionProcess ? notificationRequest : nil)
    }
  }

  static func route(lockHolderName: String, signingIn: Bool) -> ClientBuildRoute {
    if signingIn { return .signInBuild }
    if lockHolderName == "nse" { return .notificationConstrainedBuild }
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
