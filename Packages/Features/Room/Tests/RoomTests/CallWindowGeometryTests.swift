import CoreGraphics
import Domain
import Foundation
import Testing

@testable import Room

struct CallWindowGeometryTests {
  private let phone = CallWindowGeometry(
    bounds: CGSize(width: 390, height: 844),
    safeArea: .init(top: 47, leading: 0, bottom: 34, trailing: 0))

  private func withKeyboard(_ overlap: CGFloat) -> CallWindowGeometry {
    var geometry = phone
    geometry.keyboardOverlap = overlap
    return geometry
  }

  @Test func theFourCornersStayClearOfTheSafeAreaAndTheBars() {
    #expect(phone.frame(at: .topLeading) == CGRect(x: 16, y: 103, width: 120, height: 180))
    #expect(phone.frame(at: .topTrailing) == CGRect(x: 254, y: 103, width: 120, height: 180))
    #expect(phone.frame(at: .bottomLeading) == CGRect(x: 16, y: 534, width: 120, height: 180))
    #expect(phone.frame(at: .bottomTrailing) == CGRect(x: 254, y: 534, width: 120, height: 180))
  }

  @Test(arguments: CallWindowCorner.allCases)
  func theWindowStaysAboveTheComposerWhenTheKeyboardIsUp(corner: CallWindowCorner) {
    let geometry = withKeyboard(336)
    let composerTop = 844 - 336 - CallWindowGeometry.composerHeight

    #expect(geometry.frame(at: corner).maxY <= composerTop)
    #expect(geometry.frame(at: corner).minY >= 47)
  }

  @Test(arguments: CallWindowCorner.allCases)
  func aShortScreenWithTheKeyboardShrinksTheWindow(corner: CallWindowCorner) {
    let geometry = CallWindowGeometry(
      bounds: CGSize(width: 844, height: 390),
      safeArea: .init(top: 0, leading: 47, bottom: 21, trailing: 47), keyboardOverlap: 180)
    let frame = geometry.frame(at: corner)

    #expect(frame.height < CallWindowGeometry.preferredSize.height)
    #expect(frame.height >= CallWindowGeometry.minimumHeight)
    #expect(frame.width / frame.height == 120.0 / 180.0)
    #expect(frame.maxY <= 390 - 180 - CallWindowGeometry.composerHeight)
    #expect(frame.minY >= 0)
    #expect(frame.minX >= 47)
    #expect(frame.maxX <= 844 - 47)
  }

  @Test(arguments: CallWindowCorner.allCases)
  func aDropSnapsToTheNearestCorner(corner: CallWindowCorner) {
    let frame = phone.frame(at: corner)
    let near = CGPoint(x: frame.midX + 30, y: frame.midY - 30)

    #expect(phone.corner(nearest: near) == corner)
  }

  @Test func aFlickPastTheEdgeSnapsToThatSide() {
    #expect(phone.corner(nearest: CGPoint(x: -500, y: -500)) == .topLeading)
    #expect(phone.corner(nearest: CGPoint(x: 2000, y: 2000)) == .bottomTrailing)
  }

  @Test func onlyAKeyboardDockedAtTheBottomCounts() {
    let bounds = CGSize(width: 390, height: 844)
    func overlap(_ y: CGFloat, _ height: CGFloat) -> CGFloat {
      CallWindowGeometry.keyboardOverlap(
        of: CGRect(x: 0, y: y, width: 390, height: height), in: bounds)
    }

    #expect(overlap(508, 336) == 336)
    #expect(overlap(844, 336) == 0)
    #expect(overlap(300, 250) == 0)
    #expect(overlap(0, 0) == 0)
    #expect(overlap(600, 336) == 244)
  }
}

@MainActor
struct CallWindowPeopleTests {
  private final class IdleSession: CallWidgetSession, @unchecked Sendable {
    let url = URL(string: "https://call.example.org/room")!
    let userId = "@me:example.org"
    func messagesToWidget() async -> AsyncStream<String> { AsyncStream { $0.finish() } }
    func receiveFromWidget(_ message: String) async {}
    func end() async {}
  }

  @Test func theMiniWindowCountsEachPersonOnce() async {
    let call = ActiveCall(
      session: IdleSession(), title: "Room",
      states: {
        AsyncStream { continuation in
          continuation.yield(
            RoomCallState(isActive: true, participants: ["@a:x", "@a:x", "@b:x"]))
          continuation.finish()
        }
      })

    await call.watchPeople()

    #expect(call.participantCount == 2)
  }
}
