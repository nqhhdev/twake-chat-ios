import AppShared
import CoreSpotlight
import Foundation
import MatrixData
import Room
import SwiftUI

@main
struct TwakeChatApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var accounts: AccountsCoordinator
  @Environment(\.scenePhase) private var scenePhase

  init() {
    MatrixPlatform.setUp()
    ProblemReportService.cleanUpAtLaunch()
    guard let registry = AccountRegistry.inAppGroup(),
      let accessGroup = Bundle.main.object(forInfoDictionaryKey: "KeychainAccessGroup") as? String
    else {
      preconditionFailure("The app's entitlements give it no App Group or Keychain access group.")
    }
    let appLock = AppLock(shared: .inAppGroup())
    let widgets = Widgets.inAppGroup(registry: registry)
    let chatIndex = ChatIndex.inAppGroup(registry: registry)
    appLock.onEnabledChange = {
      widgets?.privacyChanged()
      chatIndex?.privacyChanged()
    }
    let composition = AppComposition(
      registry: registry, accessGroup: accessGroup, appLock: appLock,
      badges: AccountBadges.inAppGroup(), calls: AccountCallAvailability.inAppGroup(),
      widgets: widgets, chatIndex: chatIndex)
    #if DEBUG
      E2EHarness.resetIfAsked(
        storeDirectory: registry.storeDirectory(for: .legacy),
        sessionStore: composition.sessionStore(.legacy), registry: registry)
    #endif
    _accounts = State(
      initialValue: AccountsCoordinator(
        registry: registry,
        legacyUserId: try? composition.sessionStore(.legacy).load()?.userId,
        badges: composition.badges, calls: composition.calls,
        scrollPlaces: ScrollPlaceStore.inAppGroup(),
        callAvailability: composition.callAvailability(),
        callDeclining: composition.callDecliner(),
        missedCalls: composition.missedCallCheck(),
        callCenter: composition.callCenter(),
        callSystem: AppComposition.callSystem,
        leftovers: LeftoverStoreSweep(registry: registry, sessionStore: composition.sessionStore),
        meetingReminders: MeetingReminders(accounts: { registry.load() }),
        widgets: widgets, chatIndex: chatIndex,
        recording: .inAppGroup(),
        makeRoot: composition.root(for:onSessionChange:)))
  }

  var body: some Scene {
    WindowGroup {
      AccountsView(accounts: accounts)
        .onChange(of: scenePhase) { _, phase in
          accounts.root.lifecycle.phaseChanged(to: phase)
          if phase == .background {
            accounts.widgets?.enteredBackground()
            accounts.chatIndex?.enteredBackground()
          }
          if phase == .active { ProblemReportService.checkRecording() }
          if phase != .inactive {
            Task { await accounts.refreshMeetingReminders() }
          }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
          accounts.root.appLock?.phaseChanged(to: phase)
          if phase == .active {
            Task { await accounts.refreshCallAvailability() }
          }
        }
        .onOpenURL { url in
          if url == SharedInbox.openURL {
            Task { await accounts.openShare() }
          } else if let link = WidgetLink(url: url) {
            Task { await accounts.open(link) }
          } else {
            accounts.root.links.handle(url)
          }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
          if let link = SpotlightRoomIndex.link(activity) {
            Task { await accounts.open(link) }
          }
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
          IncomingLink.deliver(activity, handle: { accounts.root.links.handle($0) }) { url in
            UIApplication.shared.open(url)
          }
        }
    }
    .commands { ChatCommands() }
  }
}
