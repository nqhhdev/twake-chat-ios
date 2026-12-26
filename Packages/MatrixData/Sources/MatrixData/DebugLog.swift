import Domain
import Foundation
import MatrixRustSDK
import os

enum DebugLog {
  static let target = "twake"

  #if DEBUG
    private static let logger = Logger(subsystem: "org.linagora.twake.chat", category: "MatrixData")
  #endif

  static func failure(_ operation: String, _ error: any Error) {
    logEvent(
      file: "DebugLog.swift", line: nil, level: .error, target: target,
      message: summary(operation, error))
    #if DEBUG
      logger.error(
        "\(operation, privacy: .public) failed: \(String(reflecting: error), privacy: .public)")
    #endif
  }

  static func summary(_ operation: String, _ error: any Error) -> String {
    "\(operation) failed: \(String(describing: type(of: error)))"
  }

  static func syncState(_ state: SyncState) {
    #if DEBUG
      logger.debug("sync \(String(describing: state), privacy: .public)")
    #endif
  }
}
