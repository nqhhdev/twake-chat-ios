import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

@testable import Room

@MainActor
struct MeetingCardViewTests {
  private let base = URL(string: "https://meet.example.org")!

  private func message(own: Bool, meeting: MeetingCard?) -> TimelineMessage {
    TimelineMessage(
      eventId: "$1", senderId: own ? "@me:example.org" : "@bob:example.org",
      senderName: own ? "Me" : "Bob", isOwn: own, date: Date(timeIntervalSince1970: 0),
      body: .text("📅 Weekly sync"), meeting: meeting)
  }

  private var card: MeetingCard {
    MeetingCard(
      title: "Weekly sync",
      schedule: .timed(
        start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600)))
  }

  private func viewModel() -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository())
  }

  @Test func joinIsACallOnlyOnTheMeetOrigin() {
    let meet = URL(string: "https://meet.example.org/abc-defg-hij")!
    let other = URL(string: "https://meet.example.org.evil.test/abc-defg-hij")!

    #expect(MeetingCardView.join(meet, meetBase: base) == .meet(meet))
    #expect(
      MeetingCardView.join(other, meetBase: base)
        == .link(other, host: "meet.example.org.evil.test"))
    #expect(MeetingCardView.join(meet, meetBase: nil) == .link(meet, host: "meet.example.org"))
    #expect(MeetingCardView.join(nil, meetBase: base) == nil)
  }

  @Test func aMeetingIsNeitherEditableNorTranslatable() {
    let model = viewModel()
    let own = message(own: true, meeting: card)

    #expect(!model.actionContext(for: own, media: []).isEditable)
    #expect(!model.canTranslate(message(own: false, meeting: card)))
    #expect(model.canTranslate(message(own: false, meeting: nil)))
    model.edit(own)
    #expect(!model.isEditing)
  }

  private func setAutomation(_ isOn: Bool) throws {
    let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
    let library = try #require(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW))
    let symbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
    typealias Setter = @convention(c) (Int32) -> Void
    unsafeBitCast(symbol, to: Setter.self)(isOn ? 1 : 0)
  }

  private func elements(in object: NSObject, seen: inout Set<ObjectIdentifier>) -> [String: Bool] {
    guard seen.insert(ObjectIdentifier(object)).inserted else { return [:] }
    var found: [String: Bool] = [:]
    if let label = object.accessibilityLabel, !label.isEmpty {
      found[label] = !object.accessibilityTraits.contains(.notEnabled)
    }
    var children = (object.accessibilityElements as? [NSObject]) ?? []
    if children.isEmpty {
      let count = object.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
      }
    }
    children += (object as? UIView)?.subviews ?? []
    for child in children {
      found.merge(elements(in: child, seen: &seen)) { first, _ in first }
    }
    return found
  }

  private static let joinHost = "meet.example.org"
  private static let calendarHost = "calendar.example.org"

  private func shownInRow(isPreview: Bool) async -> [String: Bool] {
    let meeting = MeetingCard(
      title: "Weekly sync", schedule: card.schedule,
      joinLink: URL(string: "https://meet.example.org/abc-defg-hij"),
      calendarLink: URL(string: "https://calendar.example.org/e/1"))
    let row = MessageRow(
      message: message(own: false, meeting: meeting),
      position: GroupPosition(isFirst: true, isLast: true), isRead: false, bubbleWidth: 300,
      viewModel: viewModel(), isPreview: isPreview)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    window.rootViewController = UIHostingController(rootView: row)
    window.isHidden = false
    defer { window.isHidden = true }
    var found: [String: Bool] = [:]
    for _ in 0..<500 {
      try? await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      var seen: Set<ObjectIdentifier> = []
      found = elements(in: window, seen: &seen)
      if found[Self.joinHost] != nil, found[Self.calendarHost] != nil { break }
    }
    return found
  }

  @Test func aMeetingRowShowsTheCardWithItsLinksOffInThePreview() async throws {
    try setAutomation(true)
    defer { try? setAutomation(false) }

    let live = await shownInRow(isPreview: false)
    let preview = await shownInRow(isPreview: true)

    #expect(live.keys.contains { $0.hasPrefix("Weekly sync, ") }, "\(live)")
    #expect(live[Self.joinHost] == true, "\(live)")
    #expect(live[Self.calendarHost] == true, "\(live)")
    #expect(preview[Self.joinHost] == false, "\(preview)")
    #expect(preview[Self.calendarHost] == false, "\(preview)")
  }
}
