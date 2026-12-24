import Domain
import Foundation
import RoomTestSupport
import SwiftUI
import Synchronization
import Testing
import UIKit

@testable import Room

private final class Previews: LinkPreviewRepository, Sendable {
  private let state = Mutex((asked: [URL](), cancelled: 0))
  private let heights = Mutex([URL: Double]())
  private let answer: LinkPreview?
  private let delay: Duration

  init(answer: LinkPreview? = nil, delay: Duration = .zero) {
    self.answer = answer
    self.delay = delay
  }

  var asked: [URL] { state.withLock { $0.asked } }
  var cancelled: Int { state.withLock { $0.cancelled } }

  func cardHeight(of url: URL, inRoom roomId: String, width: Double) -> Double? {
    heights.withLock { $0[url] }
  }

  func noteCardHeight(_ height: Double, of url: URL, inRoom roomId: String, width: Double) {
    heights.withLock { $0[url] = height }
  }

  func preview(of url: URL, inRoom roomId: String) async -> LinkPreview? {
    state.withLock { $0.asked.append(url) }
    do {
      try await Task.sleep(for: delay)
    } catch {
      state.withLock { $0.cancelled += 1 }
    }
    return answer
  }
}

@MainActor
struct LinkPreviewCardTests {
  private let link = URL(string: "https://twake.app/page")!
  private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 800))

  private func room(_ previews: Previews) -> RoomViewModel {
    RoomViewModel(
      roomId: "!r", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository(), linkPreviews: previews)
  }

  private func row(_ text: String, in room: RoomViewModel) -> MessageRow {
    MessageRow(
      message: TimelineMessage(
        eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
        date: Date(timeIntervalSince1970: 0), body: .text(text)),
      position: .alone, isRead: false, bubbleWidth: 340, viewModel: room)
  }

  private func ownRow(
    _ link: URL, eventId: String?, sendState: TimelineMessage.SendState, in room: RoomViewModel
  ) -> MessageRow {
    MessageRow(
      message: TimelineMessage(
        eventId: eventId, senderId: "@me:example.org", senderName: "Me", isOwn: true,
        date: Date(timeIntervalSince1970: 0), body: .text(link.absoluteString),
        sendState: sendState),
      position: .alone, isRead: false, bubbleWidth: 340, viewModel: room)
  }

  private func height(of row: MessageRow) -> CGFloat {
    UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: 393, height: 2_000)).height
  }

  private func show(_ view: some View) {
    window.rootViewController = UIHostingController(rootView: view)
    window.isHidden = false
    window.layoutIfNeeded()
  }

  private func until(_ condition: () -> Bool) async {
    for _ in 0..<5_000 where !condition() {
      try? await Task.sleep(for: .milliseconds(1))
    }
    #expect(condition())
  }

  private var card: LinkPreview {
    LinkPreview(url: link, title: "Twake", description: nil, siteName: nil, image: nil)
  }

  @Test func aRowWithALinkAsksForItsPreviewAndShowsTheCard() async {
    let previews = Previews(answer: card)
    let room = room(previews)
    let message = row("see \(link.absoluteString)", in: room)
    let before = height(of: message)
    show(message)
    await until { room.shownPreview(of: link) != nil }
    #expect(previews.asked == [link])
    #expect(height(of: message) > before)
  }

  @Test func onlyASentMessageAsksForItsPreview() async throws {
    let previews = Previews()
    let room = room(previews)
    let sending = try #require(URL(string: "https://twake.app/sending"))
    let failed = try #require(URL(string: "https://twake.app/failed"))
    let unnamed = try #require(URL(string: "https://twake.app/unnamed"))
    show(
      VStack {
        ownRow(sending, eventId: nil, sendState: .sending, in: room)
        ownRow(failed, eventId: nil, sendState: .failed(isRecoverable: false), in: room)
        ownRow(unnamed, eventId: nil, sendState: .sent, in: room)
        ownRow(link, eventId: "$sent", sendState: .sent, in: room)
      })
    await until { previews.asked.contains(link) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(previews.asked == [link])
  }

  @Test func aShownPreviewIsNotAskedAgain() async {
    let previews = Previews(answer: card)
    let room = room(previews)
    await room.loadLinkPreview(of: link)
    await room.loadLinkPreview(of: link)
    #expect(previews.asked == [link])
  }

  @Test func aCardSeenBeforeKeepsItsSpaceUntilItIsBack() async {
    let previews = Previews(answer: card)
    let first = room(previews)
    let text = "see \(link.absoluteString)"
    show(row(text, in: first))
    await until { previews.cardHeight(of: link, inRoom: "!r", width: 0) != nil }
    let withCard = height(of: row(text, in: first))

    let reopened = room(previews)
    #expect(reopened.shownPreview(of: link) == nil)
    #expect(abs(height(of: row(text, in: reopened)) - withCard) < 1)
  }

  @Test func theSpaceOfACardThatNoLongerComesIsGivenBack() async {
    let previews = Previews()
    let room = room(previews)
    let message = row("see \(link.absoluteString)", in: room)
    let before = height(of: message)
    previews.noteCardHeight(120, of: link, inRoom: "!r", width: 0)
    #expect(height(of: message) > before + 100)

    await room.loadLinkPreview(of: link)
    #expect(height(of: message) == before)
  }

  @Test func aLinkWithoutAPreviewLeavesTheBubbleAsItWas() async {
    let previews = Previews()
    let room = room(previews)
    let message = row("see \(link.absoluteString)", in: room)
    let before = height(of: message)
    show(message)
    await until { previews.asked == [link] }
    #expect(height(of: message) == before)
  }

  @Test func leavingTheScreenCancelsTheRequest() async {
    let previews = Previews(answer: card, delay: .seconds(60))
    let room = room(previews)
    show(row("see \(link.absoluteString)", in: room))
    await until { previews.asked == [link] }
    show(Color.clear)
    await until { previews.cancelled == 1 }
    #expect(room.shownPreview(of: link) == nil)
  }
}
