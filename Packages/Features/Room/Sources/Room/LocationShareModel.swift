import Domain
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class LocationShareModel {
  static let fixLifetime: TimeInterval = 60

  private(set) var access = LocationAccess.undetermined
  private(set) var fix: DeviceFix?
  private(set) var hasFailed = false
  private(set) var isSystemLocationOff = false
  private(set) var hasShared = false
  var pin: GeoPoint?

  private var isAway = false
  private var hasAnnounced = false
  private let announce: (String) -> Void
  private let locator: any DeviceLocating
  private let now: () -> Date

  init(
    locator: any DeviceLocating, now: @escaping () -> Date = Date.init,
    announce: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
  ) {
    self.locator = locator
    self.now = now
    self.announce = announce
  }

  static func openingCenter(secondsFromGMT: Int) -> GeoPoint {
    GeoPoint(latitude: 25, longitude: min(180, max(-180, Double(secondsFromGMT) / 240)))
  }

  var isApproximate: Bool { access == .granted(isApproximate: true) }

  var isLocating: Bool {
    guard case .granted = access else { return false }
    return fix == nil && !hasFailed
  }

  var canAskOwnPosition: Bool { access != .denied && !isSystemLocationOff }

  var remainingFixLifetime: TimeInterval? {
    fix.map { max(0, Self.fixLifetime - now().timeIntervalSince($0.date)) }
  }

  func start() {
    locator.onEvent = { [weak self] in self?.receive($0) }
    access = locator.access
    refresh()
  }

  func stop() {
    locator.onEvent = nil
  }

  func leave() {
    isAway = true
    fix = nil
  }

  func comeBack() {
    guard isAway else { return }
    isAway = false
    hasAnnounced = false
    access = locator.access
    refresh()
  }

  func checkSystemLocation() async {
    isSystemLocationOff = await locator.isSystemLocationOff()
  }

  func locate() {
    guard !isAway else { return }
    hasFailed = false
    switch access {
    case .undetermined: locator.requestAccess()
    case .granted: locator.requestFix()
    case .denied: break
    }
  }

  func dropStaleFix() {
    guard let fix, isStale(fix) else { return }
    self.fix = nil
    refresh()
  }

  func shareOwnPosition() -> LocationShare? {
    dropStaleFix()
    guard let fix else {
      hasAnnounced = false
      return nil
    }
    return share(LocationShare(point: fix.point, accuracy: fix.accuracy, kind: .ownPosition))
  }

  func sharePin() -> LocationShare? {
    guard let pin else { return nil }
    return share(LocationShare(point: pin, kind: .pin))
  }

  private func share(_ location: LocationShare) -> LocationShare? {
    guard !hasShared else { return nil }
    hasShared = true
    return location
  }

  private func refresh() {
    if case .granted = access { locate() }
  }

  private func isStale(_ fix: DeviceFix) -> Bool {
    abs(now().timeIntervalSince(fix.date)) >= Self.fixLifetime
  }

  private func receive(_ event: DeviceLocationEvent) {
    switch event {
    case .access(let new):
      guard new != access else { return }
      access = new
      fix = nil
      refresh()
    case .fix(let new):
      guard !isAway else { return }
      if isStale(new) {
        hasFailed = fix == nil
      } else {
        fix = new
        hasFailed = false
        if !hasAnnounced {
          hasAnnounced = true
          announce(localized("Your position is ready."))
        }
      }
    case .failed:
      hasFailed = fix == nil
    }
  }
}
