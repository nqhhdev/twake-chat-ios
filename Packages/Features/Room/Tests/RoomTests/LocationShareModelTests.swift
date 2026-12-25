import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
private final class FakeLocator: DeviceLocating {
  var onEvent: ((DeviceLocationEvent) -> Void)?
  var access: LocationAccess
  private(set) var accessRequests = 0
  private(set) var fixRequests = 0

  init(_ access: LocationAccess) {
    self.access = access
  }

  func requestAccess() { accessRequests += 1 }
  func requestFix() { fixRequests += 1 }

  func change(to new: LocationAccess) {
    access = new
    onEvent?(.access(new))
  }
}

@MainActor
struct LocationShareModelTests {
  private let fix = DeviceFix(point: GeoPoint(latitude: 48.85, longitude: 2.35), accuracy: 12)

  @Test func nothingIsAskedBeforeTheSheetOpens() {
    let locator = FakeLocator(.undetermined)
    let model = LocationShareModel(locator: locator)
    #expect(locator.accessRequests == 0)
    #expect(locator.fixRequests == 0)
    model.start()
    #expect(locator.accessRequests == 1)
    #expect(locator.fixRequests == 0)
  }

  @Test func grantedAccessGivesAPositionToShare() {
    let locator = FakeLocator(.undetermined)
    let model = LocationShareModel(locator: locator)
    model.start()
    locator.change(to: .granted(isApproximate: false))
    #expect(locator.fixRequests == 1)
    #expect(model.ownPosition == nil)
    #expect(model.isLocating)
    locator.onEvent?(.fix(fix))
    #expect(
      model.ownPosition
        == LocationShare(point: fix.point, accuracy: 12, kind: .ownPosition))
    #expect(!model.isLocating)
  }

  @Test func deniedAccessLeavesThePinAndSendsNothingUntilItIsPlaced() {
    let locator = FakeLocator(.denied)
    let model = LocationShareModel(locator: locator)
    model.start()
    #expect(locator.accessRequests == 0)
    #expect(locator.fixRequests == 0)
    #expect(model.ownPosition == nil)
    #expect(model.pinnedPlace == nil)
    model.pin = fix.point
    #expect(model.pinnedPlace == LocationShare(point: fix.point, kind: .pin))
  }

  @Test func approximateAccessIsSaidAndARevokedOneForgetsThePosition() {
    let locator = FakeLocator(.granted(isApproximate: true))
    let model = LocationShareModel(locator: locator)
    model.start()
    #expect(model.isApproximate)
    locator.onEvent?(.fix(fix))
    locator.change(to: .denied)
    #expect(model.ownPosition == nil)
    #expect(!model.isApproximate)
  }

  @Test func aFailedFixIsSaidAndCanBeAskedAgain() {
    let locator = FakeLocator(.granted(isApproximate: false))
    let model = LocationShareModel(locator: locator)
    model.start()
    locator.onEvent?(.failed)
    #expect(model.hasFailed)
    model.locate()
    #expect(!model.hasFailed)
    #expect(locator.fixRequests == 2)
  }
}
