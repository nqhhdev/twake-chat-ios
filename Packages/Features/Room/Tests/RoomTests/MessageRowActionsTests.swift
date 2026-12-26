import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

@testable import Room

@MainActor
struct MessageRowActionsTests {
  private func actionNames(in object: NSObject, seen: inout Set<ObjectIdentifier>) -> Set<String> {
    guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
    var names = Set(object.accessibilityCustomActions?.map(\.name) ?? [])
    var children = (object.accessibilityElements as? [NSObject]) ?? []
    if children.isEmpty {
      let count = object.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
      }
    }
    children += (object as? UIView)?.subviews ?? []
    for child in children {
      names.formUnion(actionNames(in: child, seen: &seen))
    }
    return names
  }

  private func message(own: Bool = false) -> TimelineMessage {
    TimelineMessage(
      eventId: "$1", senderId: own ? "@me:x" : "@bob:x", senderName: own ? "Me" : "Bob",
      isOwn: own, date: Date(timeIntervalSince1970: 0), body: .text("Hi"))
  }

  private func viewModel(repository: FakeTimelineRepository = FakeTimelineRepository())
    -> RoomViewModel
  {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: repository, media: FakeMediaRepository())
  }

  private func meetingMessage(_ meeting: MeetingCard) -> TimelineMessage {
    TimelineMessage(
      eventId: "$1", senderId: "@bob:x", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 0), body: .text("📅 Weekly sync"), meeting: meeting)
  }

  @Test func aMeetingMessageOffersAddToCalendar() {
    let viewModel = viewModel()
    let start = Date(timeIntervalSince1970: 0)
    let message = meetingMessage(
      MeetingCard(title: "Weekly sync", schedule: .timed(start: start, end: start)))

    let context = viewModel.actionContext(for: message, media: [message])
    _ = viewModel.perform(.addToCalendar, on: message, media: [message])

    #expect(MessageActionPages.all(context).contains(.addToCalendar))
    #expect(viewModel.calendarDraft?.title == "Weekly sync")
  }

  @Test func theCalendarEventTakesTheDraft() {
    let start = Date(timeIntervalSince1970: 0)
    let zone = TimeZone(identifier: "Europe/Paris")
    let card = MeetingCard(
      title: "Weekly sync", schedule: .timed(start: start, end: start.addingTimeInterval(3600)),
      joinLink: URL(string: "https://meet.example.org/abc"), timeZone: zone)

    let event = EventFields()
    CalendarEventEditor.fill(event, with: CalendarEventDraft(meeting: card, roomId: "!r:x"))

    #expect(event.title == "Weekly sync")
    #expect(event.startDate == start)
    #expect(event.endDate == start.addingTimeInterval(3600))
    #expect(event.timeZone == zone)
    #expect(event.url == card.joinLink)
    #expect(event.location == "https://meet.example.org/abc")
    #expect(event.notes?.contains("links.twake.app/chat/") == true)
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
      title: "Weekly sync",
      schedule: .timed(
        start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600)),
      joinLink: URL(string: "https://meet.example.org/abc-defg-hij"),
      calendarLink: URL(string: "https://calendar.example.org/e/1"))
    let row = MessageRow(
      message: meetingMessage(meeting),
      position: GroupPosition(isFirst: true, isLast: true), isRead: false, bubbleWidth: 300,
      viewModel: viewModel(), isPreview: isPreview)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    window.rootViewController = UIHostingController(rootView: row)
    window.isHidden = false
    defer { window.isHidden = true }
    var found: [String: Bool] = [:]
    await waitUntil {
      try? await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      var seen: Set<ObjectIdentifier> = []
      found = elements(in: window, seen: &seen)
      return found[Self.joinHost] != nil && found[Self.calendarHost] != nil
    }
    return found
  }

  @Test func aMeetingRowShowsTheCardWithItsLinksOffInThePreview() async throws {
    try turnOnAccessibilityAutomation()

    let live = await shownInRow(isPreview: false)
    let preview = await shownInRow(isPreview: true)

    #expect(live.keys.contains { $0.hasPrefix("Weekly sync, ") }, "\(live)")
    #expect(live[Self.joinHost] == true, "\(live)")
    #expect(live[Self.calendarHost] == true, "\(live)")
    #expect(preview[Self.joinHost] == false, "\(preview)")
    #expect(preview[Self.calendarHost] == false, "\(preview)")
  }

  @Test func theRowCarriesItsAccessibilityActions() async throws {
    try turnOnAccessibilityAutomation()
    let row = MessageRow(
      message: message(), position: GroupPosition(isFirst: true, isLast: true), isRead: false,
      bubbleWidth: 300, viewModel: viewModel())
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    window.rootViewController = UIHostingController(rootView: row)
    window.isHidden = false
    defer { window.isHidden = true }
    var names: Set<String> = []
    await waitUntil {
      try? await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      var seen: Set<ObjectIdentifier> = []
      names = actionNames(in: window, seen: &seen)
      return !names.isEmpty
    }

    #expect(names.contains("Message actions"))
  }

  @Test func namedActionsAreOfferedToVoiceOverAndSwitchControl() {
    func offered(
      voiceOver: Bool = false, switchControl: Bool = false, isPreview: Bool = false,
      isSelecting: Bool = false, isFocused: Bool = false
    ) -> Bool {
      NamedMessageAction.isOffered(
        voiceOver: voiceOver, switchControl: switchControl, isPreview: isPreview,
        isSelecting: isSelecting, isFocused: isFocused)
    }

    #expect(!offered())
    #expect(offered(voiceOver: true))
    #expect(offered(switchControl: true))
    #expect(!offered(voiceOver: true, isPreview: true))
    #expect(!offered(voiceOver: true, isSelecting: true))
    #expect(!offered(voiceOver: true, isFocused: true))
  }

  @Test func aReplyCanBeWrittenWithTheNamedActionAlone() async {
    let repository = FakeTimelineRepository()
    let room = viewModel(repository: repository)

    room.perform(named: .menu(.reply), on: message(), album: nil)
    room.draft = "answer"
    await room.send()

    #expect(repository.calls.contains(.reply("answer", "$1")))
  }

  @Test func deleteByNameOnlyAsksFirst() {
    let room = viewModel()
    let example = message(own: true)

    room.perform(named: .menu(.delete), on: example, album: nil)

    #expect(room.actionRequest == .delete(example))
  }

  @Test func onlyTheTextFieldCountsAsTyping() async {
    let room = viewModel()
    room.composerText = "ping"
    #expect(room.typedEdits == 1)
    room.composerText = "ping"
    #expect(room.typedEdits == 1)

    await room.send()

    #expect(room.draft.isEmpty)
    #expect(room.typedEdits == 1)
    room.draft = "restored"
    #expect(room.typedEdits == 1)
  }
}

private final class EventFields: CalendarEventFields {
  var title: String!
  var isAllDay = false
  var timeZone: TimeZone?
  var startDate: Date!
  var endDate: Date!
  var url: URL?
  var location: String?
  var notes: String?
}
