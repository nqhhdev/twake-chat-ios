import ChatListTestSupport
import DesignSystem
import Domain
import Foundation
import Testing
import UIKit

@testable import ChatList

actor PreviewTimeline: TimelineRepository {
  private(set) var opens = 0
  private(set) var closes = 0
  private(set) var marksAsRead = 0
  private nonisolated let items: AsyncStream<[TimelineItem]>
  private nonisolated let publish: AsyncStream<[TimelineItem]>.Continuation

  init() { (items, publish) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

  func open() async throws(TimelineError) -> AsyncStream<[TimelineItem]> {
    opens += 1
    return items
  }
  func loadOlder() async throws(TimelineError) -> Bool { false }
  func close() async {
    closes += 1
    publish.finish()
  }
  func markAsRead() async { marksAsRead += 1 }

  func send(text: String) async throws(TimelineError) {}
  func send(emote text: String) async throws(TimelineError) {}
  func sendAttachment(
    _ attachment: OutgoingAttachment, progress: @escaping UploadProgress
  ) async throws(TimelineError) {}
  func createPoll(_ draft: PollDraft) async throws(TimelineError) {}
  func sendLocation(
    _ location: LocationShare, replyTo eventId: String?
  ) async throws(TimelineError) {}
  func vote(_ answerIds: [String], in pollEventId: String) async throws(TimelineError) {}
  func endPoll(_ pollEventId: String) async throws(TimelineError) {}
  func setTyping(_ isTyping: Bool) async {}
  func typingMembers() async -> AsyncStream<[String]> { AsyncStream { $0.finish() } }
  func reply(text: String, to eventId: String) async throws(TimelineError) {}
  func edit(eventId: String, content: EditedMessage) async throws(TimelineError) {}
  func redact(eventId: String) async throws(TimelineError) {}
  func toggleReaction(_ key: String, on eventId: String) async throws(TimelineError) {}
  func setPinned(_ pinned: Bool, eventId: String) async throws(TimelineError) {}
  func forward(eventId: String, to roomId: String) async throws(TimelineError) {}
  func loadDraft() async -> String? { nil }
  func saveDraft(_ text: String) async {}
  func retrySend(transactionId: String) async {}
  func retryDecryption(sessionIds: [String]) async {}
  func discardUnsent(transactionId: String) async throws(TimelineError) {}
  func report(eventId: String, reason: String?) async throws(TimelineError) {}
  func ignore(userId: String) async throws(TimelineError) {}
  func recentReactions() async -> [String] { [] }
  func addRecentReaction(_ key: String) async {}
  func identityWarnings() async -> AsyncStream<[IdentityWarning]> { AsyncStream { $0.finish() } }
  func accept(_ warning: IdentityWarning) async throws(TimelineError) {}
  func botCommands() async -> [BotCommand] { [] }
  func send(command: BotCommand, text: String) async throws(TimelineError) {}
  func editHistory(of eventId: String) async -> [MessageVersion]? { nil }
  func threads() async -> [ThreadListEntry] { [] }
}

@MainActor
struct ChatPreviewMenuTests {
  private final class Animator: NSObject, UIContextMenuInteractionCommitAnimating {
    var preferredCommitStyle = UIContextMenuInteractionCommitStyle.pop
    var previewViewController: UIViewController?
    private(set) var completions: [() -> Void] = []

    func addAnimations(_ animations: @escaping () -> Void) {}
    func addCompletion(_ completion: @escaping () -> Void) { completions.append(completion) }
  }

  private final class Opened {
    var rooms: [String] = []
  }

  private let room = RoomSummary(
    id: "!a:x", name: "A", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
    mentionCount: 0, isMuted: false)
  private let timeline = PreviewTimeline()
  private let opened = Opened()

  private func waitUntil(
    _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    for _ in 0..<100_000 {
      if await condition() { return }
      await Task.yield()
    }
    Issue.record("The condition never became true", sourceLocation: sourceLocation)
  }

  private func coordinator() -> PreviewContextMenuCoordinator {
    let viewModel = ChatListViewModel(
      repository: FakeRoomListRepository(), previewTimeline: { [timeline] _ in timeline },
      logOut: { true })
    let modifier = RoomContextMenu(
      room: room, viewModel: viewModel, sections: { [] },
      open: { [opened, room] in opened.rooms.append(room.id) })
    return PreviewContextMenuCoordinator(menu: modifier.menu)
  }

  private var configuration: UIContextMenuConfiguration {
    UIContextMenuConfiguration(identifier: nil, previewProvider: nil, actionProvider: nil)
  }

  private func shown() async -> PreviewContextMenuCoordinator {
    let coordinator = coordinator()
    _ = coordinator.showPreview()
    await waitUntil { await timeline.opens == 1 }
    return coordinator
  }

  private func expectReleased() async {
    await waitUntil { await timeline.closes == 1 }
    let reads = await timeline.marksAsRead
    #expect(reads == 0)
  }

  @Test func nothingOpensBeforeTheMenuShows() async {
    let coordinator = coordinator()
    _ = coordinator.contextMenuInteraction(
      coordinator.interaction, configurationForMenuAtLocation: .zero)

    let opens = await timeline.opens
    #expect(opens == 0)
  }

  @Test func aTapOnThePreviewOpensTheChatOnceTheMenuIsGoneAndReleasesTheTimeline() async {
    let coordinator = await shown()
    let animator = Animator()

    coordinator.contextMenuInteraction(
      coordinator.interaction, willPerformPreviewActionForMenuWith: configuration,
      animator: animator)

    #expect(opened.rooms.isEmpty)
    #expect(animator.preferredCommitStyle == .dismiss)
    for completion in animator.completions { completion() }
    #expect(opened.rooms == [room.id])
    await expectReleased()
  }

  @Test func dismissingTheMenuReleasesTheTimeline() async {
    let coordinator = await shown()

    coordinator.contextMenuInteraction(
      coordinator.interaction, willEndFor: configuration, animator: nil)

    await expectReleased()
    #expect(opened.rooms.isEmpty)
  }

  @Test func aRemovedRowReleasesTheTimeline() async {
    let coordinator = await shown()
    let cell = UICollectionViewCell()
    coordinator.attach(to: cell)

    coordinator.detach()

    await expectReleased()
  }

  @Test func sendingTheAppToTheBackgroundReleasesTheTimeline() async {
    let coordinator = await shown()

    NotificationCenter.default.post(
      name: UIApplication.didEnterBackgroundNotification, object: nil)

    await expectReleased()
    withExtendedLifetime(coordinator) {}
  }

  @Test func theRowsInteractionKeepsNothingAlive() async {
    weak var released: PreviewContextMenuCoordinator?
    let cell = UICollectionViewCell()
    weak var interaction: UIContextMenuInteraction?
    do {
      let coordinator = coordinator()
      coordinator.attach(to: cell)
      released = coordinator
      interaction = coordinator.interaction
      #expect(coordinator.interaction.view === cell)
      coordinator.detach()
      #expect(coordinator.interaction.view == nil)
    }

    #expect(released == nil)
    #expect(!cell.interactions.contains { $0 === interaction })
  }
}
