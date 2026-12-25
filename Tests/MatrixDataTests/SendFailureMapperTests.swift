import Domain
import Testing

@testable import MatrixData

struct SendFailureMapperTests {
  @Test func everyWedgeErrorHasAReason() {
    #expect(
      TimelineItemMapper.sendFailure(
        .insecureDevices(userDeviceMap: ["@a:x": ["D1", "D2"]]), isRecoverable: false)
        == .insecureDevices(["@a:x": ["D1", "D2"]]))
    #expect(
      TimelineItemMapper.sendFailure(
        .identityViolations(users: ["@a:x", "@b:x"]), isRecoverable: false)
        == .identityChanged(["@a:x", "@b:x"]))
    #expect(
      TimelineItemMapper.sendFailure(.crossVerificationRequired, isRecoverable: false)
        == .verifyThisDevice)
    #expect(
      TimelineItemMapper.sendFailure(.expiredAccessToken, isRecoverable: false) == .sessionExpired)
    #expect(
      TimelineItemMapper.sendFailure(.missingMediaContent, isRecoverable: false) == .invalidMedia)
    #expect(
      TimelineItemMapper.sendFailure(.invalidMimeType(mimeType: "x/y"), isRecoverable: false)
        == .invalidMedia)
    #expect(
      TimelineItemMapper.sendFailure(.genericApiError(msg: "M_FORBIDDEN"), isRecoverable: false)
        == .server("M_FORBIDDEN"))
  }

  @Test(arguments: [true, false])
  func anEventOverTheServersLimitIsTooLong(_ isRecoverable: Bool) {
    #expect(
      TimelineItemMapper.sendFailure(
        .genericApiError(msg: "[413 / M_TOO_LARGE] event too large"), isRecoverable: isRecoverable)
        == .tooLong)
  }

  @Test func aRecoverableApiErrorIsTheNetwork() {
    #expect(
      TimelineItemMapper.sendFailure(.genericApiError(msg: "offline"), isRecoverable: true)
        == .network)
    #expect(
      TimelineItemMapper.sendFailure(
        .sendingFailed(error: .genericApiError(msg: "offline"), isRecoverable: true)) == .network)
  }

  @Test func onlyAFailedSendHasAReason() {
    #expect(TimelineItemMapper.sendFailure(nil) == nil)
    #expect(TimelineItemMapper.sendFailure(.sent(eventId: "$1")) == nil)
    #expect(TimelineItemMapper.sendFailure(.notSentYet(progress: nil)) == nil)
  }
}
