import AppShared
import Authentication
import ChatList
import DesignSystem
import Domain
import People
import Room
import Settings
import SwiftUI

/// The signed-in screens, laid out as twake-on-matrix `AppAdaptiveScaffold` (ADR 0022) inside Apple's system tab view
/// (owner decision 2026-11-13): Contacts, Chats and Settings are SwiftUI `Tab`s in a `.sidebarAdaptable` `TabView`, so
/// iOS draws its own tab bar (or sidebar where the system offers one) on every screen, folded or unfolded. On a phone
/// held upright and on a folded Duo a chat is pushed over the list and hides the tab bar, as Messages does; from 905 pt
/// the chat list is a 472 pt column beside the open chat. Folding, unfolding or rotating keeps the tab and the chat. The
/// shell joins the features, which do not know each other (ADR 0005).
struct ChatShell: View {
  enum Destination: String, Hashable {
    case contacts, chats, settings
  }

  let chatList: ChatListViewModel
  let signedIn: SignedInViewModel
  let settings: SettingsViewModel
  /// Opens the room of a tapped notification.
  let push: PushCenter
  /// Matrix links tapped in the app or handed to it.
  @Bindable var links: LinkRouter
  /// Items other apps shared, waiting for a chat.
  let shares: ShareCenter
  /// Makes a people search; the closure it is given opens the chat it found or created.
  let makePeopleSearch:
    (PeopleSearchViewModel.Mode, @escaping @MainActor (String, String) -> Void) ->
      PeopleSearchViewModel
  /// Makes a room's screen model; the closure it is given closes the room (after the user left it).
  let makeRoom: (RoomSummary, @escaping @MainActor () -> Void) -> RoomViewModel
  /// Whether this session can read encrypted messages; asked once after sign-in, to offer the way to fix it.
  var checkSession: (@Sendable () async -> SessionWarning?)?
  /// Meet calls of the account (#92); without it a room offers no call and shows call links as plain text.
  var meetCalls: (any MeetCallRepository)?
  var roomCalls: (any RoomCallRepository)?
  var makePhoneContacts: (() -> PhoneContactsViewModel?)?
  var makeTwakeContacts: (() -> TwakeContactsViewModel?)?
  var syncStates: @Sendable () -> AsyncStream<SyncState> = { AsyncStream { $0.finish() } }
  var isLocked = false

  /// How the shell lays out a screen of `width` points (safe areas included, as Flutter measures).
  struct Layout: Equatable {
    /// The chat list beside the chat (ADR 0022).
    let isTwoColumn: Bool

    init(width: CGFloat) {
      isTwoColumn = TwakeLayout.isTwoColumn(width: width)
    }
  }

  @State private var destination = Destination.chats
  @State private var room: RoomViewModel?
  @State private var isRoomPushed = false
  @State private var newChat: PeopleSearchViewModel?
  /// The draft chat with someone picked on a member's profile or in the chat list search.
  @State private var draftChat: PeopleSearchViewModel?
  @State private var contacts: PeopleSearchViewModel?
  @State private var phoneContacts: PhoneContactsViewModel?
  @State private var twakeContacts: TwakeContactsViewModel?
  @State private var settingsPage: SettingsPage? = .security
  /// Privacy & Security over the chat, from the banner that warns encrypted messages may not show.
  @State private var isFixingSession = false
  @State private var sessionPrompt = SessionPrompt()
  @State private var quickSwitcher: QuickSwitcherViewModel?
  @State private var chatIdsAtOpen: [String] = []
  @State private var isChatSearchRequested = false
  @State private var isRoomSearchRequested = false
  @State private var isPageOverList = false
  @State private var shellWindow = ShellWindow()
  @Environment(\.scenePhase) private var scenePhase
  @Environment(CallCenter.self) private var callCenter
  @Environment(\.personCaller) private var personCaller
  @Environment(\.isAppLocked) private var isAppLocked
  @Environment(AccountsCoordinator.self) private var accounts: AccountsCoordinator?
  @Environment(SceneRestoration.self) private var restoration: SceneRestoration?
  @SceneStorage("restoration.place") private var storedPlace = ""
  @State private var slot: AccountSlot?

  var body: some View {
    GeometryReader { geometry in
      // Flutter's breakpoints compare the whole screen width (MediaQuery), safe areas included.
      let layout = Layout(
        width: geometry.size.width + geometry.safeAreaInsets.leading
          + geometry.safeAreaInsets.trailing)
      TabView(selection: $destination) {
        Tab("Contacts", systemImage: "person.2", value: Destination.contacts) {
          NavigationStack { contactsContent }
        }
        Tab("Chats", systemImage: "message", value: Destination.chats) {
          chatsContent(isTwoColumn: layout.isTwoColumn)
        }
        Tab("Settings", systemImage: "gearshape", value: Destination.settings) {
          settingsContent(isTwoColumn: layout.isTwoColumn)
        }
      }
      .tabViewStyle(.sidebarAdaptable)
      .modifier(
        KeepsPlace(
          place: place(isTwoColumn: layout.isTwoColumn),
          isReady: SceneRestoration.canRestore(isLocked: isLocked, phase: scenePhase),
          begin: beginRestoring, restore: restoreChat, save: keep,
          isInBackground: scenePhase == .background,
          reachedBackground: { restoration?.appReachedBackground() },
          choice: SceneRestoration.Choice(
            tab: destination.rawValue, filter: chatList.filter.rawValue,
            folderId: chatList.selectedFolderId, roomId: room?.roomId,
            isSearching: !chatList.query.isEmpty),
          chose: { restoration?.personChose($0) })
      )
      // A request from another of the user's devices opens the verification sheet wherever the user is.
      .task { await settings.verification?.follow() }
      .task { _ = await roomCalls?.isAvailable() }
      .task(id: layout.isTwoColumn) {
        for await level in MemoryPressure.levels() {
          guard let room,
            Self.releasesRoom(
              on: level, isRoomPushed: isRoomPushed, isTwoColumn: layout.isTwoColumn,
              holdsNothingUnsaved: room.holdsNothingUnsaved)
          else { continue }
          self.room = nil
        }
      }
      .task { [chatList, callCenter] in
        chatList.isInCall = { [weak callCenter] in callCenter?.isInCall(roomId: $0) ?? false }
      }
      .sheet(
        isPresented: Binding(
          get: { settings.verification?.isPresentingRequest == true },
          set: { if !$0 { Task { await settings.verification?.dismiss() } } })
      ) {
        if let verification = settings.verification {
          VerificationSheet(viewModel: verification)
        }
      }
      .modifier(StartsPersonCall(push: push, callCenter: callCenter))
      .onChange(of: push.pendingRoomId, initial: true) { _, roomId in
        guard let roomId else { return }
        let fallbackName = push.pendingRoomName ?? "…"
        let threadId = push.pendingThreadId
        push.pendingRoomId = nil
        push.pendingRoomName = nil
        push.pendingThreadId = nil
        restoration?.cancel()
        destination = .chats
        Task { await openWhenKnown(roomId, name: fallbackName, thread: threadId) }
      }
      .onChange(of: isRoomPushed) { _, pushed in
        if !pushed { room?.leaveChat() }
      }
      .onDisappear { room?.leaveChat() }
      .onChange(of: chatList.leftRoomIds) { old, left in
        for roomId in left.subtracting(old) { push.roomLeft?(roomId) }
        if let room, left.contains(room.roomId) { room.leaveChat() }
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { Task { await chatList.retryUndecryptedPreviews() } }
      }
      .onReceive(NotificationCenter.default.publisher(for: .encryptionKeysImported)) { _ in
        Task { await chatList.retryUndecryptedPreviews() }
      }
      .task(id: chatList.loadedRooms.isEmpty) {
        if !chatList.loadedRooms.isEmpty { await chatList.retryUndecryptedPreviews() }
      }
      .onChange(of: push.pendingDraftUserId, initial: true) { _, userId in
        guard let userId else { return }
        push.pendingDraftUserId = nil
        restoration?.cancel()
        let search = makePeopleSearch(.direct) { roomId, name in
          draftChat = nil
          open(
            RoomSummary(
              id: roomId, name: name, lastMessageText: nil, lastMessageSender: nil,
              lastActivity: nil))
        }
        search.draft(with: Person(id: userId, displayName: nil))
        // A member's profile is a sheet that closes as this arrives; a sheet shown while another closes is
        // dropped.
        Task {
          try? await Task.sleep(for: .milliseconds(500))
          draftChat = search
        }
      }
      .sheet(item: $draftChat) { search in
        if let person = search.draftChat {
          DraftChatScreen(person: person, viewModel: search)
        }
      }
      .onChange(of: shares.suggested?.roomId, initial: true) { _, roomId in
        guard let roomId else { return }
        restoration?.cancel()
        destination = .chats
        Task {
          guard let summary = await chatList.summary(for: roomId) else {
            return shares.pickInstead(of: roomId)
          }
          guard let share = shares.takeSuggested(for: roomId) else { return }
          open(summary)
          room?.receive(share)
        }
      }
      .onChange(of: links.opening, initial: true) { _, opening in
        guard let opening else { return }
        links.opening = nil
        restoration?.cancel()
        destination = .chats
        Task {
          await openWhenKnown(opening.roomId, name: "…", at: opening.eventId)
          if let draft = opening.draft, let room, room.roomId == opening.roomId {
            await room.offerDraft(draft)
          }
        }
      }
      .modifier(OfferedDraftAlert(room: room))
      .sheet(item: $links.joining) { joining in JoinRoomSheet(joining: joining, router: links) }
      .quickSwitcher($quickSwitcher)
      .sheet(item: $newChat) { search in NewChatScreen(viewModel: search) }
      .modifier(
        OffersChatShortcuts(
          items: shortcutItems(shortcutContext(isTwoColumn: layout.isTwoColumn)),
          shell: shellWindow)
      )
      .task { await sessionPrompt.start(checking: checkSession) }
      .sheet(
        isPresented: $isFixingSession,
        onDismiss: {
          Task { await room?.refreshSessionWarning() }
          Task { await sessionPrompt.refresh(checking: checkSession) }
        }
      ) {
        NavigationStack {
          SettingsPageView(page: .security, viewModel: settings)
            .task { await settings.load() }
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { isFixingSession = false }
              }
            }
        }
      }
      .sheet(
        isPresented: Binding(
          get: { shares.pending != nil },
          set: { if !$0, shares.pending != nil { shares.cancel() } }
        )
      ) {
        if let items = shares.pending {
          ShareTargetSheet(
            items: items, rooms: Self.shareTargets(chatList.state),
            onPick: { summary in
              guard let share = shares.take() else { return }
              destination = .chats
              open(summary)
              room?.receive(share)
            },
            onCancel: { shares.cancel() },
            search: { await chatList.olderRooms(named: $0) })
        }
      }
      .confirmationDialog(
        "Chat with \(links.person ?? "")?",
        isPresented: Binding(get: { links.person != nil }, set: { if !$0 { links.person = nil } }),
        titleVisibility: .visible
      ) {
        if let person = links.person {
          Button("Message") { Task { await links.message(person) } }
          Button("Copy ID") { UIPasteboard.general.string = person }
        }
      }
      .alert(
        links.errorMessage ?? "",
        isPresented: Binding(
          get: { links.errorMessage != nil && links.joining == nil },
          set: { if !$0 { links.clearError() } })
      ) {
        Button("OK", role: .cancel) {}
      }
      // A matrix.to link in a message opens here; any other link goes to the system (Safari).
      .environment(
        \.openURL, OpenURLAction { url in links.handle(url) ? .handled : .systemAction }
      )
      .minimizesCall(
        callCenter,
        when: [
          settings.verification?.isPresentingRequest == true, shares.pending != nil,
          links.joining != nil, links.errorMessage != nil,
        ]
      )
      .twakeTabBarMinimizesOnScroll()
      .tint(SysColors.primary)
      .modifier(
        StopsVoiceOnLeavingRoom(
          roomId: Self.openRoom(
            room?.roomId, on: destination, isPushed: isRoomPushed, isTwoColumn: layout.isTwoColumn),
          player: callCenter.voicePlayer))
    }
  }

  private func beginRestoring() {
    guard slot == nil, let restoration, let current = accounts?.rootSlot else { return }
    slot = current
    let place = restoration.begin(
      storedPlace, slot: current,
      takingOwn: {
        UIApplication.shared.supportsMultipleScenes ? nil : accounts?.takeOpenPlace(for: current)
      })
    guard let place else { return }
    destination = Destination(rawValue: place.tab) ?? .chats
    chatList.restoreSelection(filter: place.filter, folderId: place.folderId)
  }

  private func keep(_ place: SavedPlace) {
    storedPlace = place.encoded
    guard let slot, restoration?.isHoldingOwnPlace != true else { return }
    accounts?.saveOpenPlace(place.encoded, for: slot)
  }

  private func restoreChat() async {
    await restoration?.restore(
      isBlocked: {
        shares.pending != nil || shares.suggested != nil || links.joining != nil
          || links.person != nil || newChat != nil || quickSwitcher != nil || callCenter.call != nil
          || callCenter.pendingJoinRoomId != nil
      },
      summary: { await chatList.summary(for: $0) },
      open: { summary, threadId in
        open(summary)
        if let threadId { room?.openThread(root: threadId) }
      })
  }

  private func place(isTwoColumn: Bool) -> SavedPlace? {
    guard let slot, restoration?.isPending != true else { return nil }
    let shown = isTwoColumn || isRoomPushed ? room : nil
    return SavedPlace(
      slot: slot.id, tab: destination.rawValue, filter: chatList.filter.rawValue,
      folderId: chatList.selectedFolderId, roomId: shown?.roomId,
      threadRootId: shown?.openedThread?.threadRootId)
  }

  static func openRoom(
    _ roomId: String?, on destination: Destination, isPushed: Bool, isTwoColumn: Bool
  ) -> String? {
    guard destination == .chats, isTwoColumn || isPushed else { return nil }
    return roomId
  }

  /// Settings: on a phone a pushed page; from 905 pt the list with the chosen page beside it, as iPad Settings.
  @ViewBuilder private func settingsContent(isTwoColumn: Bool) -> some View {
    if isTwoColumn {
      HStack(spacing: 0) {
        NavigationStack {
          SettingsScreen(viewModel: settings, selection: $settingsPage)
            .toolbar { ToolbarItem(placement: .topBarLeading) { AccountSwitcherMenu() } }
        }
        .ignoresSafeArea(.container, edges: .trailing)
        .frame(width: TwakeLayout.listColumnWidth)
        Rectangle().fill(SysColors.surface).frame(width: 1)
        NavigationStack {
          SettingsPageView(page: settingsPage ?? .security, viewModel: settings)
            .id(settingsPage)
        }
      }
      .background(SysColors.background)
    } else {
      NavigationStack {
        SettingsScreen(viewModel: settings)
          .toolbar { ToolbarItem(placement: .topBarLeading) { AccountSwitcherMenu() } }
      }
    }
  }

  /// The Contacts tab keeps its search while the app runs; a contact opens their chat in the Chats tab.
  private var contactsContent: some View {
    Group {
      if let contacts {
        ContactsScreen(
          viewModel: contacts, phoneContacts: phoneContacts, twakeContacts: twakeContacts,
          caller: personCaller)
      } else {
        Color.clear
      }
    }
    .task {
      guard contacts == nil else { return }
      phoneContacts = makePhoneContacts?()
      twakeContacts = makeTwakeContacts?()
      contacts = makePeopleSearch(.direct) { roomId, name in
        destination = .chats
        open(
          RoomSummary(
            id: roomId, name: name, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil)
        )
      }
    }
  }

  /// The chat list, with the open chat beside it from 905 pt, or pushed over it below. Beside the chat the open room is
  /// highlighted in the list; on a phone the chat covers the list, so nothing is.
  @ViewBuilder private func chatsContent(isTwoColumn: Bool) -> some View {
    if isTwoColumn {
      HStack(spacing: 0) {
        NavigationStack { chatListScreen(isBesideChat: true) }
          .frame(width: TwakeLayout.listColumnWidth)
        Rectangle().fill(SysColors.surface).frame(width: 1)
        NavigationStack {
          if let room {
            RoomScreen(
              viewModel: room, meetCalls: meetCalls, roomCalls: roomCalls, callCenter: callCenter,
              searchRequest: $isRoomSearchRequested
            )
            .id(room.roomId)
            .onAppear { push.openRoomId = room.roomId }
            .onDisappear {
              if push.openRoomId == room.roomId { push.openRoomId = nil }
            }
          } else {
            TwakeLogo(TwakeLogo.welcomeResource)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .background(SysColors.background)
          }
        }
        // Another chat starts its own stack: the details or search pushed over the last one must not stay.
        .id(room?.roomId)
      }
      .background(SysColors.background)
    } else {
      NavigationStack {
        chatListScreen(isBesideChat: false)
          .navigationDestination(isPresented: $isRoomPushed) {
            if let room {
              // The composer takes the bottom of the screen, so the tab bar steps aside, as in Messages.
              RoomScreen(
                viewModel: room, meetCalls: meetCalls, roomCalls: roomCalls, callCenter: callCenter,
                searchRequest: $isRoomSearchRequested
              )
              .id(room.roomId)
              .onAppear { push.openRoomId = room.roomId }
              .onDisappear {
                if push.openRoomId == room.roomId { push.openRoomId = nil }
              }
              .toolbar(.hidden, for: .tabBar)
            }
          }
      }
    }
  }

  private func chatListScreen(isBesideChat: Bool) -> some View {
    ChatListScreen(
      viewModel: chatList, selectedRoomId: isBesideChat ? room?.roomId : nil,
      onSelect: { open($0) },
      onCompose: startNewChat, isBesideChat: isBesideChat, syncStates: syncStates,
      searchRequest: $isChatSearchRequested, isPageOverList: $isPageOverList
    )
    .toolbar { ToolbarItem(placement: .topBarLeading) { AccountSwitcherMenu() } }
    // Beside the chat the list does not reach the trailing edge, yet it is handed the inset of the side strip and the
    // system tab bar there, which left an empty band on the unfolded Duo; the chat column keeps that inset.
    .ignoresSafeArea(.container, edges: isBesideChat ? .trailing : [])
    .safeAreaInset(edge: .top, spacing: 0) {
      if let warning = sessionPrompt.warning {
        SessionPromptBanner(
          warning: warning, onFix: { isFixingSession = true }, onLater: { sessionPrompt.dismiss() })
      }
    }
  }

  /// The compose button in the chat list's navigation bar: the new chat sheet, which opens the chat it finds or makes.
  private func startNewChat() {
    newChat = makePeopleSearch(.direct) { roomId, name in
      newChat = nil
      open(
        RoomSummary(
          id: roomId, name: name, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil))
    }
  }

  /// Every chat the user is in, whatever the list's search and filter show.
  static func shareTargets(_ state: ChatListViewModel.State) -> [RoomSummary] {
    guard case .loaded(let rooms) = state else { return [] }
    return rooms.filter { !$0.isInvite }
  }

  /// Waits for the room list to know `roomId` (cold start from a notification or a link), then opens it.
  private func openWhenKnown(
    _ roomId: String, name: String, at eventId: String? = nil, thread threadId: String? = nil
  ) async {
    let summary =
      await chatList.summary(for: roomId, waitingUpTo: .seconds(10))
      ?? RoomSummary(
        id: roomId, name: name, lastMessageText: nil, lastMessageSender: nil, lastActivity: nil)
    open(summary, at: eventId)
    if let threadId, let room, room.roomId == roomId, room.openedThread?.threadRootId != threadId {
      room.openThread(root: threadId)
    }
  }

  /// Opens a room; with an event, scrolls to that message once the room shows (a link to a message).
  private func open(_ summary: RoomSummary, at eventId: String? = nil) {
    push.openRoomId = summary.id
    if let room, room.roomId == summary.id {
      if let eventId { Task { await room.jump(toEvent: eventId, maxPages: 50) } }
    } else {
      let made = makeRoom(summary) { [room = $room, pushed = $isRoomPushed] in
        Self.close(room, pushed: pushed)
      }
      chatIdsAtOpen = chatList.shownChatIds
      made.pendingEventId = eventId
      made.onFixSession = { [fixing = $isFixingSession] in fixing.wrappedValue = true }
      made.personVerification = settings.verification
      room?.leaveChat()
      room = made
    }
    isRoomPushed = true
  }

  static func releasesRoom(
    on level: MemoryPressureLevel, isRoomPushed: Bool, isTwoColumn: Bool,
    holdsNothingUnsaved: Bool
  ) -> Bool {
    level == .critical && !isRoomPushed && !isTwoColumn && holdsNothingUnsaved
  }

  private static func close(_ room: Binding<RoomViewModel?>, pushed: Binding<Bool>) {
    pushed.wrappedValue = false
    room.wrappedValue?.leaveChat()
    room.wrappedValue = nil
  }

  private func shortcutContext(isTwoColumn: Bool) -> ChatShortcutContext {
    ChatShortcutContext(
      isLocked: isLocked,
      isCallFullScreen: callCenter.call != nil && !callCenter.isMinimized,
      isAppLocked: isAppLocked, openPrompts: openPrompts,
      destination: destination, isTwoColumn: isTwoColumn, isRoomPushed: isRoomPushed,
      isPageOverList: isPageOverList,
      roomId: room?.roomId,
      canSearchRoom: room?.canSearch == true && room?.openedThread == nil,
      chatIds: chatList.shownChatIds, chatIdsAtOpen: chatIdsAtOpen,
      listCount: chatList.listTitles.count)
  }

  private var openPrompts: [Bool] {
    [
      newChat != nil, draftChat != nil, quickSwitcher != nil, isFixingSession,
      shares.pending != nil, links.joining != nil, links.person != nil, links.errorMessage != nil,
      settings.verification?.isPresentingRequest == true,
    ]
  }

  private func shortcutItems(_ context: ChatShortcutContext) -> [ChatShortcutItem] {
    ChatShortcut.all.compactMap { shortcut in
      guard let action = context.action(for: shortcut) else { return nil }
      return ChatShortcutItem(shortcut: shortcut, title: title(of: shortcut)) { perform(action) }
    }
  }

  private func title(of shortcut: ChatShortcut) -> String {
    switch shortcut {
    case .newChat: String(localized: "New chat")
    case .quickSwitcher: String(localized: "Open a chat")
    case .searchChats: String(localized: "Search chats")
    case .searchMessages: String(localized: "Search messages")
    case .previousChat: String(localized: "Previous chat")
    case .nextChat: String(localized: "Next chat")
    case .list(let index): chatList.listTitles[index]
    case .settings: String(localized: "Settings")
    case .closeChat: String(localized: "Close chat")
    }
  }

  private func perform(_ action: ChatShortcutAction) {
    guard !shellWindow.isSomethingPresented else { return }
    restoration?.cancel()
    switch action {
    case .startNewChat: startNewChat()
    case .openQuickSwitcher:
      quickSwitcher = QuickSwitcherViewModel(list: chatList) { summary in
        quickSwitcher = nil
        destination = .chats
        open(summary)
      }
    case .searchChats:
      destination = .chats
      isChatSearchRequested = true
    case .searchOpenChat: isRoomSearchRequested = true
    case .openChat(let roomId):
      guard let summary = chatList.shownChats.first(where: { $0.id == roomId }) else { return }
      destination = .chats
      open(summary)
    case .selectList(let index):
      destination = .chats
      chatList.selectList(at: index)
    case .showSettings: destination = .settings
    case .closeChat: Self.close($room, pushed: $isRoomPushed)
    }
  }
}

private struct StartsPersonCall: ViewModifier {
  let push: PushCenter
  let callCenter: CallCenter

  func body(content: Content) -> some View {
    content.onChange(of: push.pendingCall, initial: true) { [push, callCenter] _, call in
      guard let call else { return }
      push.pendingCall = nil
      callCenter.requestCallBack(roomId: call.roomId, isVoice: call.isVoice)
      push.pendingRoomName = call.name
      push.pendingRoomId = call.roomId
      Task { [weak callCenter] in
        try? await Task.sleep(for: CallKitReporter.answerTimeout)
        guard callCenter?.isCallBack(roomId: call.roomId) == true else { return }
        _ = callCenter?.takePendingJoin(roomId: call.roomId)
      }
    }
  }
}

private struct KeepsPlace: ViewModifier {
  let place: SavedPlace?
  let isReady: Bool
  let begin: @MainActor () -> Void
  let restore: @MainActor () async -> Void
  let save: @MainActor (SavedPlace) -> Void
  let isInBackground: Bool
  let reachedBackground: @MainActor () -> Void
  let choice: SceneRestoration.Choice
  let chose: @MainActor (SceneRestoration.Choice) -> Void

  func body(content: Content) -> some View {
    content
      .onAppear { begin() }
      .task(id: isReady) {
        if isReady { await restore() }
      }
      .onChange(of: place) { _, place in
        if let place { save(place) }
      }
      .onChange(of: isInBackground) { _, isInBackground in
        guard isInBackground else { return }
        reachedBackground()
        if let place { save(place) }
      }
      .onChange(of: choice) { _, choice in chose(choice) }
  }
}

private struct StopsVoiceOnLeavingRoom: ViewModifier {
  let roomId: String?
  let player: VoiceMessagePlayer

  func body(content: Content) -> some View {
    content
      .onChange(of: roomId) { closed, _ in
        if let closed { player.leftRoom(closed) }
      }
      .onDisappear { player.stop() }
  }
}

extension View {
  func minimizesCall(_ center: CallCenter, when prompts: [Bool]) -> some View {
    onChange(of: prompts, initial: true) { old, new in
      let isFirst = old == new
      if zip(old, new).contains(where: { $1 && (isFirst || !$0) }) { center.minimize() }
    }
  }
}

private struct OfferedDraftAlert: ViewModifier {
  let room: RoomViewModel?

  func body(content: Content) -> some View {
    content.alert(
      "Replace your unsent message?", isPresented: isOffering, presenting: room?.offeredDraft
    ) { text in
      Button("Replace", role: .destructive) { room?.replaceDraft(with: text) }
      Button("Keep", role: .cancel) {}
    } message: { _ in
      Text("This chat already has a message you have not sent.")
    }
  }

  private var isOffering: Binding<Bool> {
    Binding(
      get: { room?.offeredDraft != nil },
      set: { if !$0 { room?.discardOfferedDraft() } })
  }
}
