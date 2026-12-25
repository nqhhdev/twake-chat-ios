import Domain
import Observation

@MainActor
@Observable
final class LocationShareModel {
  private(set) var access = LocationAccess.undetermined
  private(set) var fix: DeviceFix?
  private(set) var hasFailed = false
  var pin: GeoPoint?

  private let locator: any DeviceLocating

  init(locator: any DeviceLocating) {
    self.locator = locator
  }

  var ownPosition: LocationShare? {
    fix.map { LocationShare(point: $0.point, accuracy: $0.accuracy, kind: .ownPosition) }
  }

  var pinnedPlace: LocationShare? {
    pin.map { LocationShare(point: $0, kind: .pin) }
  }

  var isApproximate: Bool { access == .granted(isApproximate: true) }

  var isLocating: Bool {
    guard case .granted = access else { return false }
    return fix == nil && !hasFailed
  }

  func start() {
    locator.onEvent = { [weak self] in self?.receive($0) }
    access = locator.access
    locate()
  }

  func stop() {
    locator.onEvent = nil
  }

  func locate() {
    hasFailed = false
    switch access {
    case .undetermined: locator.requestAccess()
    case .granted: locator.requestFix()
    case .denied: break
    }
  }

  private func receive(_ event: DeviceLocationEvent) {
    switch event {
    case .access(let new):
      guard new != access else { return }
      access = new
      fix = nil
      if case .granted = new { locate() }
    case .fix(let new):
      fix = new
      hasFailed = false
    case .failed:
      hasFailed = fix == nil
    }
  }
}
