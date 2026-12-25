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
  private func setAutomation(_ isOn: Bool) throws {
    let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
    let library = try #require(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW))
    let symbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
    typealias Setter = @convention(c) (Int32) -> Void
    unsafeBitCast(symbol, to: Setter.self)(isOn ? 1 : 0)
  }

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

  @Test func theRowCarriesItsAccessibilityActions() async throws {
    try setAutomation(true)
    defer { try? setAutomation(false) }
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
