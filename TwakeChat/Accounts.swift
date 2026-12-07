import AppShared
import Domain
import Foundation
import MatrixData
import Observation
import Room
import SwiftUI

@MainActor @Observable
final class AccountsCoordinator {
  enum Notice: Equatable {
    case alreadyAdded(String)
    case full

    var message: String {
      switch self {
      case .alreadyAdded(let userId):
        String(localized: "\(userId) is already signed in on this device.")
      case .full: String(localized: "You can add up to \(AccountList.maximum) accounts.")
      }
    }
  }

  typealias MakeRoot =
    @MainActor (AccountSlot, @escaping @Sendable (SessionChange) -> Void) -> RootCoordinator

  private(set) var root: RootCoordinator
  private(set) var rootSlot: AccountSlot
  private(set) var list: AccountList
  private(set) var adding: RootCoordinator?
  var notice: Notice?

  @ObservationIgnored private(set) var addingSlot: AccountSlot?
  @ObservationIgnored private let registry: AccountRegistry
  @ObservationIgnored private let makeRoot: MakeRoot
  @ObservationIgnored private let relay: SessionRelay
  @ObservationIgnored private let badges: AccountBadges?
  @ObservationIgnored private let calls: AccountCallAvailability?
  @ObservationIgnored private let callAvailability: (any CallAvailabilitySource)?
  @ObservationIgnored private let callDeclining: (any CallDeclining)?
  @ObservationIgnored private let inbox: SharedInbox?

  init(
    registry: AccountRegistry, legacyUserId: String?, badges: AccountBadges? = nil,
    calls: AccountCallAvailability? = nil,
    callAvailability: (any CallAvailabilitySource)? = nil,
    callDeclining: (any CallDeclining)? = nil,
    inbox: SharedInbox? = SharedInbox.inAppGroup(),
    makeRoot: @escaping MakeRoot
  ) {
    let list = registry.migrate(legacyUserId: legacyUserId)
    let slot = list.active?.slot ?? list.slotForSignIn()
    let relay = SessionRelay()
    self.registry = registry
    self.makeRoot = makeRoot
    self.relay = relay
    self.badges = badges
    self.calls = calls
    self.callAvailability = callAvailability
    self.callDeclining = callDeclining
    self.inbox = inbox
    self.list = list
    rootSlot = slot
    root = makeRoot(slot, relay.forward(slot))
    relay.target = self
    AppDelegate.push = root.push
    AppDelegate.accounts = self
    CallKitReporter.shared.onAnswer = { [weak self] ring in self?.answer(ring) }
    CallKitReporter.shared.onDecline = { [weak self] ring in
      Task { await self?.decline(ring) }
    }
    root.shareSuggestions.accountUserId = activeUserId
  }

  var canAddAccount: Bool { !list.isFull && adding == nil }

  var activeUserId: String? { list.account(slot: rootSlot)?.userId }

  func switchTo(userId: String) {
    guard let record = list.account(userId: userId), record.slot != rootSlot else { return }
    registry.update { $0.activate(userId: userId) }
    reloadList()
    install(makeRoot(record.slot, relay.forward(record.slot)), slot: record.slot)
  }

  func handle(_ action: NotificationAction) async {
    if action.kind == .open, let ring = action.ring, ring.isRinging() {
      answer(ring)
      return
    }
    if let userId = action.userId, userId != activeUserId, list.account(userId: userId) != nil {
      switchTo(userId: userId)
    }
    await root.push.handle(action)
  }

  func answer(_ ring: CallRing, center: CallCenter = .shared) {
    if let userId = ring.accountUserId, userId != activeUserId, list.account(userId: userId) != nil
    {
      switchTo(userId: userId)
    }
    center.pendingJoinRoomId = ring.roomId
    if !ring.roomName.isEmpty { root.push.pendingRoomName = ring.roomName }
    root.push.pendingRoomId = ring.roomId
    Task {
      try? await Task.sleep(for: Self.answerTimeout)
      guard center.call == nil, center.pendingJoinRoomId == ring.roomId else { return }
      center.pendingJoinRoomId = nil
      CallKitReporter.shared.endPendingAnswer()
    }
  }

  static let answerTimeout: Duration = .seconds(30)

  func decline(_ ring: CallRing) async {
    if let userId = ring.accountUserId, userId != activeUserId {
      guard let slot = list.account(userId: userId)?.slot else { return }
      await callDeclining?.decline(
        roomId: ring.roomId, eventId: ring.eventId, accountSlot: slot.id)
      return
    }
    await root.roomCalls?.decline(roomId: ring.roomId, notificationEventId: ring.eventId)
  }

  func refreshCallAvailability() async {
    guard let calls, let callAvailability else { return }
    for account in list.accounts {
      let value = await callAvailability.availability(forUserId: account.userId)
      calls.recordKnown(value.knownAvailable, for: account.slot)
    }
  }

  func openShare() {
    if let userId = inbox?.pending()?.accountUserId, userId != activeUserId,
      list.account(userId: userId) != nil
    {
      switchTo(userId: userId)
    }
    root.shares.load()
  }

  func startAddingAccount() {
    guard canAddAccount else { return }
    let slot = list.slotForSignIn()
    addingSlot = slot
    adding = makeRoot(slot, relay.forward(slot))
  }

  func cancelAddingAccount() async {
    guard let adding, let slot = addingSlot else { return }
    self.adding = nil
    addingSlot = nil
    await adding.retire()
    if list.account(slot: slot) == nil {
      try? FileManager.default.removeItem(at: registry.storeDirectory(for: slot))
    }
  }

  func sessionChanged(_ change: SessionChange, in slot: AccountSlot) async {
    switch change {
    case .signedIn(let userId):
      let result = registry.update { $0.add(userId: userId, slot: slot) }
      reloadList()
      if slot == rootSlot { root.shareSuggestions.accountUserId = activeUserId }
      guard slot == addingSlot, let added = adding else { return }
      adding = nil
      addingSlot = nil
      switch result {
      case .added:
        install(added, slot: slot)
      case .alreadyAdded, .full:
        notice = result == .full ? .full : .alreadyAdded(userId)
        await added.discardSession()
        await added.retire()
      }
    case .signedOut:
      registry.update { _ = $0.remove(slot: slot) }
      badges?.forget(slot)
      calls?.forget(slot)
      reloadList()
      guard slot == rootSlot, let next = list.active, next.slot != slot else { return }
      install(makeRoot(next.slot, relay.forward(next.slot)), slot: next.slot)
    }
  }

  private func reloadList() {
    list = registry.load() ?? list
  }

  private func install(_ newRoot: RootCoordinator, slot: AccountSlot) {
    let old = root
    Task { await CallCenter.shared.end() }
    let carriesShare = old.shares.pending != nil || old.shares.suggested != nil
    root = newRoot
    rootSlot = slot
    AppDelegate.push = newRoot.push
    newRoot.shareSuggestions.accountUserId = activeUserId
    if carriesShare { newRoot.shares.load() }
    Task { await old.retire() }
  }
}

@MainActor
final class SessionRelay {
  weak var target: AccountsCoordinator?

  nonisolated func forward(_ slot: AccountSlot) -> @Sendable (SessionChange) -> Void {
    { change in
      Task { @MainActor in await self.target?.sessionChanged(change, in: slot) }
    }
  }
}

struct AccountsView: View {
  let accounts: AccountsCoordinator

  var body: some View {
    RootView(coordinator: accounts.root)
      .id(ObjectIdentifier(accounts.root))
      .overlay { CallOverlay() }
      .environment(accounts)
      .sheet(isPresented: isAdding) {
        if let adding = accounts.adding {
          RootView(coordinator: adding)
            .overlay(alignment: .topTrailing) {
              Button("Cancel") { Task { await accounts.cancelAddingAccount() } }
                .padding()
            }
        }
      }
      .alert("Account not added", isPresented: hasNotice) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(accounts.notice?.message ?? "")
      }
  }

  private var isAdding: Binding<Bool> {
    Binding(
      get: { accounts.adding != nil },
      set: { if !$0 { Task { await accounts.cancelAddingAccount() } } })
  }

  private var hasNotice: Binding<Bool> {
    Binding(get: { accounts.notice != nil }, set: { if !$0 { accounts.notice = nil } })
  }
}

struct AccountSwitcherMenu: View {
  @Environment(AccountsCoordinator.self) private var accounts: AccountsCoordinator?

  var body: some View {
    if let accounts {
      Menu {
        ForEach(accounts.list.accounts) { account in
          Button {
            accounts.switchTo(userId: account.userId)
          } label: {
            if account.userId == accounts.activeUserId {
              Label(account.userId, systemImage: "checkmark")
            } else {
              Text(account.userId)
            }
          }
        }
        Divider()
        Button {
          accounts.startAddingAccount()
        } label: {
          Label("Add account", systemImage: "person.badge.plus")
        }
        .disabled(!accounts.canAddAccount)
      } label: {
        Image(systemName: "person.crop.circle")
      }
      .accessibilityLabel("Accounts")
    }
  }
}
