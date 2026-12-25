import Foundation

public struct LocationShare: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case ownPosition
    case pin
  }

  public let point: GeoPoint
  public let accuracy: Double?
  public let kind: Kind

  public init(point: GeoPoint, accuracy: Double? = nil, kind: Kind) {
    self.point = point
    self.accuracy = accuracy
    self.kind = kind
  }

  public var geoUri: String {
    let uri = String(format: "geo:%.6f,%.6f", point.latitude, point.longitude)
    guard let accuracy, accuracy >= 0 else { return uri }
    return uri + String(format: ";u=%.0f", accuracy.rounded(.up))
  }

  public var body: String {
    String(format: "📍 %.6f, %.6f", point.latitude, point.longitude)
  }
}
