import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import Testing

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
}
