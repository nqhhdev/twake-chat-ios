import Testing

@testable import Domain

struct LocationShareTests {
  @Test func writesAGeoUriWithSixDecimals() {
    let share = LocationShare(
      point: GeoPoint(latitude: 48.858_370_4, longitude: -2.5), kind: .pin)
    #expect(share.geoUri == "geo:48.858370,-2.500000")
    #expect(share.body == "📍 48.858370, -2.500000")
  }

  @Test func addsTheAccuracyInWholeMetresRoundedUp() {
    let point = GeoPoint(latitude: 1, longitude: 2)
    let share = LocationShare(point: point, accuracy: 12.2, kind: .ownPosition)
    #expect(share.geoUri == "geo:1.000000,2.000000;u=13")
    #expect(GeoPoint(geoUri: share.geoUri) == point)
    #expect(
      LocationShare(point: point, accuracy: -1, kind: .ownPosition).geoUri
        == "geo:1.000000,2.000000")
  }
}
