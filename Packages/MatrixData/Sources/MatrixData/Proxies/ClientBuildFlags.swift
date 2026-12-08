import Foundation
import MatrixRustSDK

enum ClientSessionMode: Equatable, Sendable {
  case signIn
  case restore(memoryConstrained: Bool)
}

enum SlidingSyncBuildChoice: Equatable, Sendable {
  case discoverNative
  case native
  case none
}

struct ClientBuildFlags: Equatable, Sendable {
  var slidingSync: SlidingSyncBuildChoice
  var memoryConstrained: Bool
}

enum ClientBuildFlagsFactory {
  static func flags(mode: ClientSessionMode, storedIsNative: Bool = true) -> ClientBuildFlags {
    switch mode {
    case .signIn:
      ClientBuildFlags(slidingSync: .discoverNative, memoryConstrained: false)
    case .restore(let memoryConstrained):
      ClientBuildFlags(
        slidingSync: storedIsNative ? .native : .none, memoryConstrained: memoryConstrained)
    }
  }

  static func versionBuilder(_ choice: SlidingSyncBuildChoice) -> SlidingSyncVersionBuilder {
    switch choice {
    case .discoverNative: .discover
    case .native: .stable
    case .none: .none
    }
  }
}
