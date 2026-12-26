import CoreGraphics
import Testing

@testable import Room

@MainActor
struct SwipeToReplyPanTests {
  @Test(arguments: [
    CGPoint(x: -300, y: 0), CGPoint(x: -300, y: 190), CGPoint(x: -300, y: -190),
  ])
  func aMostlyHorizontalDragToTheLeadingSideSwipes(velocity: CGPoint) {
    #expect(SwipeToReplyPan.begins(velocity: velocity))
  }

  @Test(arguments: [
    CGPoint(x: 0, y: 900), CGPoint(x: 0, y: -900), CGPoint(x: -300, y: 210),
    CGPoint(x: 300, y: 0), .zero,
  ])
  func everyOtherDragIsLeftToTheTimelineAndTheNavigation(velocity: CGPoint) {
    #expect(!SwipeToReplyPan.begins(velocity: velocity))
  }
}
