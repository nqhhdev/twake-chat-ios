import Domain
import MatrixRustSDK

enum LocationSend {
  static func assetType(of kind: LocationShare.Kind) -> AssetType {
    switch kind {
    case .ownPosition: .sender
    case .pin: .pin
    }
  }

  static func assetName(of kind: LocationShare.Kind) -> String {
    switch assetType(of: kind) {
    case .sender: "m.self"
    case .pin: "m.pin"
    case .unknown: ""
    }
  }
}
