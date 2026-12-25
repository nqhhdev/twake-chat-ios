import CoreLocation
import Domain
import Foundation

enum LocationAccess: Equatable {
  case undetermined
  case denied
  case granted(isApproximate: Bool)
}

struct DeviceFix: Equatable {
  let point: GeoPoint
  let accuracy: Double
  let date: Date
}

enum DeviceLocationEvent: Equatable {
  case access(LocationAccess)
  case fix(DeviceFix)
  case failed
}

@MainActor
protocol DeviceLocating: AnyObject {
  var onEvent: ((DeviceLocationEvent) -> Void)? { get set }
  var access: LocationAccess { get }
  func requestAccess()
  func requestFix()
  func isSystemLocationOff() async -> Bool
}

@MainActor
final class SystemLocator: NSObject, DeviceLocating, @preconcurrency CLLocationManagerDelegate {
  var onEvent: ((DeviceLocationEvent) -> Void)?

  private lazy var manager: CLLocationManager = {
    let manager = CLLocationManager()
    manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    manager.delegate = self
    return manager
  }()

  var access: LocationAccess {
    switch manager.authorizationStatus {
    case .notDetermined: .undetermined
    case .authorizedAlways, .authorizedWhenInUse:
      .granted(isApproximate: manager.accuracyAuthorization == .reducedAccuracy)
    default: .denied
    }
  }

  func requestAccess() {
    manager.requestWhenInUseAuthorization()
  }

  func requestFix() {
    manager.requestLocation()
  }

  func isSystemLocationOff() async -> Bool {
    await Task.detached { !CLLocationManager.locationServicesEnabled() }.value
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    onEvent?(.access(access))
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let location = locations.last, location.horizontalAccuracy >= 0 else { return }
    onEvent?(
      .fix(
        DeviceFix(
          point: GeoPoint(
            latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
          accuracy: location.horizontalAccuracy, date: location.timestamp)))
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
    onEvent?(.failed)
  }
}
