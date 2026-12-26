import Domain
import Foundation
import Testing

@testable import Room

@MainActor
private final class FakeLocator: DeviceLocating {
  var onEvent: ((DeviceLocationEvent) -> Void)?
  var access: LocationAccess
  var isOff = false
  private(set) var accessRequests = 0
  private(set) var fixRequests = 0

  init(_ access: LocationAccess) {
    self.access = access
  }

  func requestAccess() { accessRequests += 1 }
  func requestFix() { fixRequests += 1 }
  func isSystemLocationOff() async -> Bool { isOff }

  func change(to new: LocationAccess) {
    access = new
    onEvent?(.access(new))
  }
}

@MainActor
private final class Clock {
  var now = Date(timeIntervalSince1970: 1_000)
}

@MainActor
struct LocationShareModelTests {
  private let clock = Clock()
  private let point = GeoPoint(latitude: 48.85, longitude: 2.35)

  private func model(_ locator: FakeLocator) -> LocationShareModel {
    let model = LocationShareModel(locator: locator, now: { [clock] in clock.now })
    model.start()
    return model
  }

  private func fix() -> DeviceFix {
    DeviceFix(point: point, accuracy: 12, date: clock.now)
  }

  @Test func permissionIsAskedOnlyWhenThePersonAsksForTheirPosition() {
    let locator = FakeLocator(.undetermined)
    let model = model(locator)
    #expect(locator.accessRequests == 0)
    #expect(model.shareOwnPosition() == nil)
    model.locate()
    #expect(locator.accessRequests == 1)
    #expect(locator.fixRequests == 0)
  }

  @Test func grantedAccessGivesAPositionToShareOnce() {
    let locator = FakeLocator(.undetermined)
    let model = model(locator)
    model.locate()
    locator.change(to: .granted(isApproximate: false))
    #expect(locator.fixRequests == 1)
    #expect(model.isLocating)
    locator.onEvent?(.fix(fix()))
    #expect(
      model.shareOwnPosition()
        == LocationShare(point: point, accuracy: 12, kind: .ownPosition))
    #expect(model.shareOwnPosition() == nil)
    model.pin = point
    #expect(model.sharePin() == nil)
  }

  @Test func deniedAccessLeavesThePinAndSendsNothingUntilItIsPlaced() {
    let locator = FakeLocator(.denied)
    let model = model(locator)
    model.locate()
    #expect(locator.accessRequests == 0)
    #expect(locator.fixRequests == 0)
    #expect(!model.canAskOwnPosition)
    #expect(model.shareOwnPosition() == nil)
    #expect(model.sharePin() == nil)
    model.pin = point
    #expect(model.sharePin() == LocationShare(point: point, kind: .pin))
  }

  @Test func leavingTheAppForgetsThePositionAndComingBackAsksAgain() {
    let locator = FakeLocator(.granted(isApproximate: false))
    let model = model(locator)
    locator.onEvent?(.fix(fix()))
    model.leave()
    locator.onEvent?(.fix(fix()))
    #expect(model.fix == nil)
    #expect(locator.fixRequests == 1)
    model.comeBack()
    #expect(model.fix == nil)
    #expect(locator.fixRequests == 2)
  }

  @Test func aPositionOlderThanAMinuteIsNotShared() {
    let locator = FakeLocator(.granted(isApproximate: false))
    let model = model(locator)
    let old = fix()
    locator.onEvent?(.fix(old))
    clock.now += 61
    #expect(model.shareOwnPosition() == nil)
    #expect(model.fix == nil)
    #expect(locator.fixRequests == 2)
    locator.onEvent?(.fix(old))
    #expect(model.fix == nil)
    #expect(model.hasFailed)
  }

  @Test func approximateAccessIsSaidAndARevokedOneForgetsThePosition() {
    let locator = FakeLocator(.granted(isApproximate: true))
    let model = model(locator)
    #expect(model.isApproximate)
    locator.onEvent?(.fix(fix()))
    locator.change(to: .denied)
    #expect(model.fix == nil)
    #expect(!model.isApproximate)
  }

  @Test func locationServicesOffForTheDeviceAreSaid() async {
    let locator = FakeLocator(.denied)
    locator.isOff = true
    let model = model(locator)
    await model.checkSystemLocation()
    #expect(model.isSystemLocationOff)
    #expect(!model.canAskOwnPosition)
  }

  @Test func aFailedFixIsSaidAndCanBeAskedAgain() {
    let locator = FakeLocator(.granted(isApproximate: false))
    let model = model(locator)
    locator.onEvent?(.failed)
    #expect(model.hasFailed)
    model.locate()
    #expect(!model.hasFailed)
    #expect(locator.fixRequests == 2)
  }

  @Test func theMapOpensOverTheTimeZoneOfTheDevice() {
    #expect(LocationShareModel.openingCenter(secondsFromGMT: 7 * 3600).longitude == 105)
    #expect(LocationShareModel.openingCenter(secondsFromGMT: 0).longitude == 0)
  }

  @Test func aPositionDatedFarInTheFutureIsNotShared() {
    let locator = FakeLocator(.granted(isApproximate: false))
    let model = model(locator)
    locator.onEvent?(
      .fix(DeviceFix(point: point, accuracy: 12, date: clock.now.addingTimeInterval(120))))
    #expect(model.fix == nil)
    locator.onEvent?(
      .fix(DeviceFix(point: point, accuracy: 12, date: clock.now.addingTimeInterval(2))))
    #expect(model.fix != nil)
  }

  @Test func aReadyPositionIsAnnouncedOncePerWait() {
    let locator = FakeLocator(.granted(isApproximate: false))
    var heard: [String] = []
    let model = LocationShareModel(
      locator: locator, now: { [clock] in clock.now }, announce: { heard.append($0) })
    model.start()
    locator.onEvent?(.fix(fix()))
    locator.onEvent?(.fix(fix()))
    #expect(heard == ["Your position is ready."])

    clock.now.addTimeInterval(120)
    #expect(model.shareOwnPosition() == nil)
    locator.onEvent?(.fix(fix()))
    #expect(heard.count == 2)
  }
}
