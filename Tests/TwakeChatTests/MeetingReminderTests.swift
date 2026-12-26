import AppShared
import Authentication
import AuthenticationTestSupport
import ChatList
import DesignSystem
import Domain
import Foundation
import RoomTestSupport
import Testing
@preconcurrency import UserNotifications
import os

@testable import Room
@testable import TwakeChat

private let alice = "@alice:a"
private let bob = "@bob:b"

private final class Center: MeetingReminderCenter, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String: UNNotificationRequest] = [:]
  private var count = 0

  var requests: [UNNotificationRequest] {
    lock.withLock { stored.values.sorted { $0.identifier < $1.identifier } }
  }
  var added: Int { lock.withLock { count } }
  var userIds: [String] {
    requests.compactMap { PushPayload.userId(in: $0.content.userInfo) }.sorted()
  }

  func pending() async -> [UNNotificationRequest] { requests }

  func add(_ request: UNNotificationRequest) async throws {
    lock.withLock {
      stored[request.identifier] = request
      count += 1
    }
  }

  func removePending(identifiers: [String]) async {
    lock.withLock {
      for identifier in identifiers { stored[identifier] = nil }
    }
  }
}

private final class Meetings: MeetingReminderRepository {
  private let state: OSAllocatedUnfairLock<MeetingReminderRoomState>
  let userId: String

  init(_ userId: String) {
    self.userId = userId
    state = OSAllocatedUnfairLock(initialState: MeetingReminderRoomState())
  }

  func set(_ room: MeetingReminderRoomState) { state.withLock { $0 = room } }

  func meetingUpdates() async -> AsyncStream<String> {
    AsyncStream {
      $0.yield("!r")
      $0.finish()
    }
  }

  func knownRoomMeetings(roomId: String) async -> [RoomMeeting]? {
    let start = Date(timeIntervalSince1970: 4_102_444_800)
    let card = MeetingCard(
      title: "Sync", schedule: .timed(start: start, end: start.addingTimeInterval(3600)),
      joinLink: URL(string: "https://meet.example/abc-defg-hij"),
      attendees: [MeetingCard.Attendee(userId: userId, name: "A")])
    return [RoomMeeting(stateKey: "k", card: card)]
  }

  func reminderRoomState(roomId: String) async -> MeetingReminderRoomState {
    state.withLock { $0 }
  }
}

private final class Capabilities: ServerCapabilitiesRepository, @unchecked Sendable {
  private let lock = NSLock()
  private var quietHours: Bool?

  func set(_ quietHours: Bool?) { lock.withLock { self.quietHours = quietHours } }

  func current() async -> ServerCapabilities { await known() ?? ServerCapabilities() }

  func known() async -> ServerCapabilities? {
    lock.withLock { quietHours }.map {
      ServerCapabilities(twakeChat: ServerCapabilities.TwakeChat(quietHoursEnabled: $0))
    }
  }

  func refresh() async -> ServerCapabilities { await current() }
}

private struct AlwaysQuiet: NotificationScheduleRepository {
  func schedule(for userId: String) async -> NotificationSchedule? {
    NotificationSchedule(enabled: true, timeZone: "UTC", days: [], start: 0, end: 60)
  }

  func save(_ schedule: NotificationSchedule, for userId: String)
    async throws(NotificationScheduleError)
  {}
}

@MainActor
struct MeetingReminderTests {
  private let center = Center()
  private let suite = "meeting-reminders.\(UUID().uuidString)"

  private func list() -> AccountList {
    var list = AccountList()
    _ = list.add(userId: alice, slot: AccountSlot.legacy)
    _ = list.add(userId: bob, slot: AccountSlot(id: "second"))
    return list
  }

  private func reminders(
    now: Date = Date(timeIntervalSince1970: 1_800_000_000)
  ) throws -> MeetingReminders {
    let defaults = try #require(UserDefaults(suiteName: suite))
    let list = list()
    return MeetingReminders(
      center: center, defaults: defaults, accounts: { list },
      now: { now })
  }

  private func clean() {
    UserDefaults.standard.removePersistentDomain(forName: suite)
  }

  private func follow(_ reminders: MeetingReminders, _ repository: Meetings) async {
    await reminders.follow(
      MeetingReminderSource(userId: repository.userId, repository: repository))
  }

  @Test func theRequestFiresAtTheInstantAndReadsBack() async throws {
    defer { clean() }
    let reminders = try reminders()
    await follow(reminders, Meetings(alice))

    let request = try #require(center.requests.first)
    let planned = try #require(MeetingReminderNotification.planned(request))
    let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)

    #expect(reminders.lead == .ten)
    #expect(trigger.nextTriggerDate() == Date(timeIntervalSince1970: 4_102_444_200))
    #expect(planned.fireAt == trigger.nextTriggerDate())
    #expect(request.content.categoryIdentifier == MeetingReminderNotification.category)
    #expect(request.content.title.contains("Sync"))
    #expect(MeetingReminderNotification.request(planned).identifier == request.identifier)
    #expect(planned.accountLabel == alice)
  }

  @Test func onlyWhatChangedIsAddedAgainAndTheSettingApplies() async throws {
    defer { clean() }
    let reminders = try reminders()
    await follow(reminders, Meetings(alice))
    await reminders.refresh()
    #expect(center.added == 1)

    await reminders.setLead(.five)
    #expect(center.added == 2)
    #expect(center.requests.count == 1)

    await reminders.setLead(.off)
    #expect(center.requests.isEmpty)

    await reminders.setLead(.fifteen)
    #expect(center.requests.count == 1)
  }

  @Test func accountsStayApartAndRemovingOneKeepsTheOther() async throws {
    defer { clean() }
    let reminders = try reminders()
    await follow(reminders, Meetings(alice))
    await follow(reminders, Meetings(bob))
    #expect(center.userIds == [alice, bob])

    await reminders.forget(userId: alice)
    #expect(center.userIds == [bob])

    let relaunched = try self.reminders()
    await follow(relaunched, Meetings(alice))
    #expect(center.userIds == [alice, bob])
  }

  @Test func mutingLeavingOrDoNotDisturbRemovesTheReminder() async throws {
    defer { clean() }
    let reminders = try reminders()
    let repository = Meetings(alice)
    await follow(reminders, repository)

    repository.set(MeetingReminderRoomState(isMuted: true))
    await reminders.refresh()
    #expect(center.requests.isEmpty)

    repository.set(MeetingReminderRoomState())
    await reminders.refresh()
    #expect(center.requests.count == 1)

    await reminders.forget(roomId: "!r", userId: alice)
    #expect(center.requests.isEmpty)

    await reminders.follow(
      MeetingReminderSource(
        userId: alice, repository: repository, isDoNotDisturbOn: { true }))
    #expect(center.requests.isEmpty)
  }

  @Test func aFailedDoNotDisturbOrQuietHoursReadKeepsTheLastAnswer() async throws {
    defer { clean() }
    let reminders = try reminders()
    let repository = Meetings(alice)
    let never = NotificationSchedule(
      enabled: true, timeZone: "UTC", days: [], start: 0, end: 60)
    var source = MeetingReminderSource(userId: alice, repository: repository)

    source.isDoNotDisturbOn = { true }
    await reminders.follow(source)
    source.isDoNotDisturbOn = { nil }
    await reminders.follow(source)
    #expect(center.requests.isEmpty)
    source.isDoNotDisturbOn = { false }
    await reminders.follow(source)
    #expect(center.requests.count == 1)

    source.schedule = { never }
    await reminders.follow(source)
    source.schedule = { throw NotificationScheduleError.requestFailed }
    await reminders.follow(source)
    #expect(center.requests.isEmpty)
    let relaunched = try self.reminders()
    await relaunched.follow(source)
    #expect(center.requests.isEmpty)
    source.schedule = { nil }
    await relaunched.follow(source)
    #expect(center.requests.count == 1)
  }

  @Test func aServerThatTurnsQuietHoursOffDropsThemAndAFailedReadDoesNot() async throws {
    defer { clean() }
    let reminders = try reminders()
    let capabilities = Capabilities()
    var source = MeetingReminderSource(userId: alice, repository: Meetings(alice))
    source.schedule = MeetingReminderSource.quietHours(
      userId: alice, capabilities: capabilities, repository: AlwaysQuiet())

    capabilities.set(true)
    await reminders.follow(source)
    capabilities.set(nil)
    await reminders.follow(source)
    #expect(center.requests.isEmpty)

    capabilities.set(false)
    await reminders.follow(source)
    #expect(center.requests.count == 1)
    capabilities.set(nil)
    await reminders.follow(source)
    #expect(center.requests.count == 1)
  }

  @Test func theJoinActionCarriesOnlyAWebLink() throws {
    var userInfo: [AnyHashable: Any] = [
      PushPayload.roomIdKey: "!r", PushPayload.userIdKey: alice,
      MeetingReminderNotification.stateKey: "k", MeetingReminderNotification.titleKey: "Sync",
      MeetingReminderNotification.linkKey: "https://meet.example/abc",
    ]
    func action(_ identifier: String) -> NotificationAction? {
      NotificationAction(
        actionIdentifier: identifier, userText: nil, userInfo: userInfo, title: "Meeting in 10")
    }

    let link = try #require(URL(string: "https://meet.example/abc"))
    #expect(action(MeetingReminderNotification.joinAction)?.kind == .join(link))
    #expect(action(MeetingReminderNotification.joinAction)?.title == "Sync")
    #expect(action(UNNotificationDefaultActionIdentifier)?.kind == .open)
    #expect(action(UNNotificationDefaultActionIdentifier)?.title == "")

    userInfo[MeetingReminderNotification.linkKey] = "javascript:alert(1)"
    #expect(action(MeetingReminderNotification.joinAction) == nil)
  }

  @Test func theCategoryHidesItsTextAndJoinOpensTheApp() throws {
    let category = try #require(
      NotificationAction.categories.first {
        $0.identifier == MeetingReminderNotification.category
      })

    #expect(!category.options.contains(.hiddenPreviewsShowTitle))
    #expect(!category.hiddenPreviewsBodyPlaceholder.isEmpty)
    #expect(category.actions.map(\.identifier) == [MeetingReminderNotification.joinAction])
    #expect(category.actions.allSatisfy { $0.options.contains(.foreground) })
  }

  @Test func joinOpensTheLinkOnlyForAnAccountOnThisDevice() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    var opened: [URL] = []
    let accounts = AccountsCoordinator(
      registry: AccountRegistry(containerURL: folder), legacyUserId: alice,
      inbox: SharedInbox(root: folder.appending(path: "Inbox", directoryHint: .isDirectory)),
      callCenter: CallCenter(),
      callSystem: CallKitReporter(provider: FakeCallProvider(), clock: TestClock()),
      temporaryFiles: TemporaryFiles(root: folder.appending(path: "Temporary")),
      storedWebData: { [] }, removeWebData: { _ in }, messageTexts: MessageTextCache(),
      images: DecodedImageCache(), openOutside: { opened.append($0) },
      makeRoot: { [folder] _, _ in
        RootCoordinator(
          repository: FakeAuthenticationRepository(),
          signInConfiguration: SignInConfiguration(
            registrationURL: nil, workplaceHomeserver: nil, defaultHomeserver: nil,
            privacyURL: URL(string: "https://twake.app/policy")!),
          webAuthenticator: ClosedWebAuthenticator(),
          shares: ShareCenter(
            inbox: SharedInbox(root: folder.appending(path: "Share", directoryHint: .isDirectory))))
      })
    let link = try #require(URL(string: "https://meet.example/abc"))
    for userId in ["@gone:x", alice] {
      let action = try #require(
        NotificationAction(
          actionIdentifier: MeetingReminderNotification.joinAction, userText: nil,
          userInfo: [
            PushPayload.roomIdKey: "!r", PushPayload.userIdKey: userId,
            MeetingReminderNotification.stateKey: "k",
            MeetingReminderNotification.linkKey: link.absoluteString,
          ], title: ""))
      await accounts.handle(action)
    }

    #expect(opened == [link])
    #expect(accounts.root.push.pendingRoomId == "!r")
  }
}
