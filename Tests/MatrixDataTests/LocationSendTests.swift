import Domain
import Testing

@testable import MatrixData

struct LocationSendTests {
  @Test func ownPositionAndPinAreSentAsTheirOwnAssetTypes() {
    #expect(LocationSend.assetName(of: .ownPosition) == "m.self")
    #expect(LocationSend.assetName(of: .pin) == "m.pin")
  }
}
