import Testing

@testable import Domain

struct MeetMicrophoneTests {
  @Test(arguments: [true, false], MeetMicrophone.Capture.allCases)
  func mutedShowsOnlyWhenTheSystemMutedAndNothingIsCaptured(
    isMutedBySystem: Bool, capture: MeetMicrophone.Capture
  ) {
    #expect(
      MeetMicrophone.showsMuted(
        isMeetCall: true, isMutedBySystem: isMutedBySystem, capture: capture)
        == (isMutedBySystem && capture == .muted))
  }

  @Test func anElementCallShowsNothing() {
    #expect(!MeetMicrophone.showsMuted(isMeetCall: false, isMutedBySystem: true, capture: .muted))
  }
}
