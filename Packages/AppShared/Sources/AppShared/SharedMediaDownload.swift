import Foundation

public struct SharedMediaDownload: Sendable {
  static let key = "media.autoDownload"
  static let qualityKey = "media.quality"

  private let suiteName: String

  public init(suiteName: String) {
    self.suiteName = suiteName
  }

  public static func inAppGroup() -> SharedMediaDownload {
    SharedMediaDownload(suiteName: AppGroupContainer.defaultGroupIdentifier)
  }

  private var defaults: UserDefaults? { SharedDefaults.open(suiteName) }

  public var value: String? { defaults?.string(forKey: Self.key) }

  public func record(_ value: String) {
    defaults?.set(value, forKey: Self.key)
  }

  public var quality: String? { defaults?.string(forKey: Self.qualityKey) }

  public func recordQuality(_ quality: String) {
    defaults?.set(quality, forKey: Self.qualityKey)
  }

  public func limit(_ request: URLRequest) -> URLRequest? {
    let value = value
    guard value != "never" else { return nil }
    var limited = request
    limited.allowsConstrainedNetworkAccess = false
    if value == "wifiOnly" { limited.allowsExpensiveNetworkAccess = false }
    return limited
  }
}
