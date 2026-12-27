import DesignSystem
import Domain
import SwiftUI
import UIKit

/// A chat, laid out as the Flutter app's chat page: the timeline, newest at the bottom, with Twake bubbles (own
/// messages on the right), day dividers and room events as centred notices, then the composer. Bubbles are at most
/// `TwakeLayout.bubbleWidth(in:)` wide, so the chat reads the same on a phone, a folded and an unfolded Duo. It holds
/// no logic.
public struct RoomScreen: View {
  @Bindable var viewModel: RoomViewModel
  @State private var details: RoomDetailsViewModel?
  @State private var search: RoomSearchViewModel?
  @Binding private var searchRequest: Bool
  @State private var isPickingDate = false
  @State private var pickedDate = Date()
  @State private var forwarding: ForwardItem?
  @State private var showsPinnedList = false
  @State private var showsJoinRequests = false
  @State private var showsThreads = false
  @State private var showsCallHistory = false
  @State private var reporting: TimelineMessage?
  @State private var reportReason = ""
  @State private var blocking: TimelineMessage?
  /// The room's Meet calls (#92); `nil` when the app gave no call repository.
  @State private var calls: MeetCallViewModel?
  @State private var roomCall: RoomCallViewModel?
  @State private var screenId = UUID()
  @Environment(\.scenePhase) private var scenePhase
  private let meetCalls: (any MeetCallRepository)?
  private let callCenter: CallCenter

  public init(
    viewModel: RoomViewModel, meetCalls: (any MeetCallRepository)? = nil,
    roomCalls: (any RoomCallRepository)? = nil, callSystem: (any CallSystemReporting)? = nil,
    callCenter: CallCenter, searchRequest: Binding<Bool> = .constant(false)
  ) {
    _searchRequest = searchRequest
    self.viewModel = viewModel
    self.meetCalls = meetCalls
    self.callCenter = callCenter
    _calls = State(
      initialValue: meetCalls.map {
        MeetCallViewModel(
          roomId: viewModel.roomId, repository: $0,
          system: callSystem ?? callCenter.callSystem, center: callCenter,
          title: { viewModel.roomName })
      })
    _roomCall = State(
      initialValue: roomCalls.map {
        RoomCallViewModel(
          roomId: viewModel.roomId, repository: $0,
          system: callSystem ?? callCenter.callSystem, center: callCenter)
      })
  }

  public var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        if let warning = viewModel.sessionWarning {
          SessionWarningBanner(warning: warning) { viewModel.onFixSession?() }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        if let warning = viewModel.identityWarnings.first {
          IdentityWarningBanner(warning: warning, onVerify: viewModel.verifyAction(for: warning)) {
            Task { await viewModel.accept(warning) }
          }
          .transition(.move(edge: .top).combined(with: .opacity))
        }
        if let request = viewModel.verificationPrompt,
          let verification = viewModel.personVerification
        {
          VerificationRequestBanner(request: request, verification: verification)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        if let roomCall, roomCall.isAvailable, roomCall.isLive {
          ActiveCallBanner(calls: roomCall, title: viewModel.roomName) { [viewModel] in
            await viewModel.picture($0)
          }
          .transition(.move(edge: .top).combined(with: .opacity))
        }
        if let joinRequests = viewModel.joinRequests {
          JoinRequestsBanner(viewModel: joinRequests) { showsJoinRequests = true }
        }
        if viewModel.threadRootId == nil {
          PinnedBanner(viewModel: viewModel)
            .contextMenu {
              if !viewModel.pinned.isEmpty {
                Button(localized("All pinned messages"), systemImage: "pin") {
                  showsPinnedList = true
                }
              }
            }
        }
        if geometry.size.width > 0 {
          timeline(screenWidth: geometry.size.width)
        } else {
          Color.clear
        }
        if let message = viewModel.errorMessage {
          Text(message)
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(SysColors.error)
            .padding(.horizontal, RoomMetrics.barInset)
            .padding(.vertical, 4)
        }
        if viewModel.unsentVoice != nil && viewModel.isComposerReplaced {
          HStack(spacing: 8) {
            Label(
              localized("Voice message not sent. It is deleted when you close the chat."),
              systemImage: "mic"
            )
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(SysColors.textSecondary)
            Spacer()
            Button(localized("Delete voice message"), systemImage: "trash", role: .destructive) {
              viewModel.discardUnsentVoice()
            }
            .labelStyle(.iconOnly)
          }
          .padding(.horizontal, RoomMetrics.barInset)
          .padding(.vertical, 4)
        }
        if viewModel.isSelectingMessages {
          MessageSelectionBar(viewModel: viewModel) { messages in
            forwarding = ForwardItem(messages: messages)
          }
          .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if viewModel.isArchived {
          ArchivedRoomBar(viewModel: viewModel)
        } else if let link = viewModel.successorLink {
          SuccessorRoomBar(link: link)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if !viewModel.canSendMessages {
          Label(localized("Only admins and moderators can post here."), systemImage: "megaphone")
            .font(.subheadline)
            .foregroundStyle(SysColors.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(.bar)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if viewModel.blockedUserId != nil {
          BlockedPersonBar(viewModel: viewModel)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
          ComposerView(viewModel: viewModel)
        }
      }
      .attachmentDrop(viewModel)
      .overlay {
        if let focus = viewModel.focus {
          MessageActionsOverlay(
            focus: focus, bubbleWidth: TwakeLayout.bubbleWidth(in: geometry.size.width),
            viewModel: viewModel,
            onForward: { messages in forwarding = ForwardItem(messages: messages) },
            onReport: { message in
              reportReason = ""
              reporting = message
            },
            onBlock: { message in blocking = message }
          )
          .transition(.opacity)
        }
      }
    }
    .sheet(item: $forwarding) { item in ForwardSheet(messages: item.messages, viewModel: viewModel)
    }
    .sheet(
      isPresented: Binding(
        get: { viewModel.historyMessage != nil }, set: { if !$0 { viewModel.historyMessage = nil } }
      )
    ) {
      if let message = viewModel.historyMessage {
        EditHistorySheet(message: message, viewModel: viewModel)
      }
    }
    .sheet(
      isPresented: Binding(
        get: { viewModel.infoMessage != nil }, set: { if !$0 { viewModel.infoMessage = nil } })
    ) {
      if let message = viewModel.infoMessage { MessageInfoSheet(message: message) }
    }
    .calendarEventEditor($viewModel.calendarDraft)
    .overlay {
      if viewModel.isPreparingShare {
        ProgressView()
          .controlSize(.large)
          .padding(24)
          .background(.regularMaterial, in: .rect(cornerRadius: 16))
          .accessibilityLabel(localized("Preparing to share"))
          .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: viewModel.isPreparingShare)
    .sheet(item: sharedFileSheet) { files in ShareSheetLink(urls: files.urls) }
    .sheet(item: $viewModel.peopleSheet) { sheet in
      PeopleListSheet(sheet: sheet, viewModel: viewModel)
    }
    .sheet(isPresented: $showsThreads) {
      ThreadsListSheet(viewModel: viewModel) { root in
        showsThreads = false
        viewModel.openThread(root: root)
      }
    }
    .sheet(isPresented: $showsPinnedList) {
      PinnedListSheet(viewModel: viewModel) { eventId in
        showsPinnedList = false
        Task { await viewModel.jump(toEvent: eventId) }
      }
    }
    .alert(
      localized("Report this message?"),
      isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } })
    ) {
      TextField(localized("Reason (optional)"), text: $reportReason)
      Button(localized("Cancel"), role: .cancel) {}
      Button(localized("Report"), role: .destructive) {
        if let message = reporting {
          Task { await viewModel.report(message, reason: reportReason) }
        }
      }
    } message: {
      Text(localized("The server's moderators will see it."))
    }
    .confirmationDialog(
      blocking.map { localized("Block \($0.senderName)?") } ?? "",
      isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }),
      titleVisibility: .visible
    ) {
      Button(localized("Block"), role: .destructive) {
        if let message = blocking { Task { await viewModel.block(message) } }
      }
    } message: {
      Text(localized("You will no longer see their messages or invitations, in any chat."))
    }
    .sensoryFeedback(.impact(weight: .medium), trigger: viewModel.focus != nil) { _, shown in shown
    }
    .background(SysColors.background)
    .overlay(alignment: .top) {
      if let toast = viewModel.toast { Toast(text: toast) }
    }
    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: viewModel.toast)
    .onChange(of: viewModel.toast) { _, toast in
      if let toast { AccessibilityNotification.Announcement(toast).post() }
    }
    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: viewModel.pinned)
    .modifier(
      MessageActionRequests(
        viewModel: viewModel,
        forward: { forwarding = ForwardItem(messages: $0) },
        report: {
          reportReason = ""
          reporting = $0
        },
        block: { blocking = $0 })
    )
    .modifier(IncomingAnnouncements(viewModel: viewModel, callCenter: callCenter))
    .task { await viewModel.refreshSessionWarning() }
    .task(id: viewModel.verificationWork) { await viewModel.prepareVerification() }
    .task { viewModel.joinRequests?.start() }
    .navigationDestination(isPresented: $showsJoinRequests) {
      if let joinRequests = viewModel.joinRequests {
        JoinRequestsScreen(viewModel: joinRequests)
      }
    }
    .onChange(of: scenePhase) { _, phase in
      viewModel.isSceneActive = phase == ScenePhase.active
      if phase == ScenePhase.active {
        Task { await viewModel.refreshSessionWarning() }
        Task { await viewModel.retryDecryption() }
        viewModel.scheduleMarkRead()
      } else {
        Task { await viewModel.composerDidLeave() }
      }
    }
    .onAppear { viewModel.screenAppeared(screenId) }
    .onDisappear {
      viewModel.screenDisappeared(screenId)
      viewModel.cancelPictureCopy()
      Task { await viewModel.composerDidLeave() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .encryptionKeysImported)) { _ in
      Task { await viewModel.decryptionKeysArrived() }
    }
    .sensoryFeedback(.success, trigger: viewModel.toast) { _, new in new != nil }
    .environment(calls)
    .task(id: viewModel.roomId) { await calls?.load() }
    .roomCalls(roomCall, roomId: viewModel.roomId, title: viewModel.roomName)
    .environment(
      \.callRowContext,
      roomCall.map {
        CallRowContext(
          calls: $0, title: viewModel.roomName, isDirect: viewModel.isDirect,
          isArchived: viewModel.isArchived, newestRingAt: viewModel.newestRingAt)
      }
    )
    .modifier(MeetCallPresentation(calls: details == nil ? calls : nil))
    .navigationTitle(viewModel.threadRootId == nil ? viewModel.roomName : localized("Thread"))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if viewModel.threadRootId != nil {
        ToolbarItem(placement: .principal) {
          VStack(spacing: 0) {
            Text(localized("Thread")).textStyle(TextStyles.titleMedium)
            Text(viewModel.roomName)
              .textStyle(TextStyles.labelSmall)
              .foregroundStyle(SysColors.textSecondary)
              .lineLimit(1)
          }
          .accessibilityElement(children: .combine)
        }
        if viewModel.canFollowThread {
          ToolbarItem(placement: .topBarTrailing) { ThreadFollowMenu(viewModel: viewModel) }
        }
      } else {
        // As in the Flutter chat, the header opens the chat details.
        ToolbarItem(placement: .principal) {
          Button {
            details = viewModel.makeDetails()
          } label: {
            HStack(spacing: 8) {
              TwakeAvatar(
                name: viewModel.roomName, size: 32, pictureID: viewModel.roomAvatar?.source,
                load: viewModel.roomAvatar.map { reference in
                  { @Sendable [viewModel] in await viewModel.picture(reference) }
                })
              VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                  Text(viewModel.roomName).textStyle(TextStyles.titleMedium).lineLimit(1)
                  if viewModel.isEncrypted {
                    Image(systemName: "lock.fill")
                      .font(.caption2)
                      .foregroundStyle(SysColors.textSecondary)
                      .accessibilityLabel(localized("Encrypted"))
                  }
                }
                if let presence = viewModel.headerSubtitle {
                  Text(presence)
                    .textStyle(TextStyles.labelSmall)
                    .foregroundStyle(
                      presence == Presence(isOnline: true).line
                        ? AnyShapeStyle(.green) : AnyShapeStyle(SysColors.textSecondary)
                    )
                    .lineLimit(1)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
              }
            }
          }
          .buttonStyle(.plain)
          .accessibilityHint(localized("Shows the chat details"))
        }
        // As in the Flutter chat: a call needs a Meet server and the right to post, since it is a message.
        if let roomCall, roomCall.isAvailable, !viewModel.isArchived {
          ToolbarItemGroup(placement: .topBarTrailing) {
            RoomCallButton(
              calls: roomCall, title: viewModel.roomName, isDirect: viewModel.isDirect)
          }
        } else if let calls, calls.baseURL != nil, viewModel.canSendMessages, !viewModel.isArchived
        {
          ToolbarItem(placement: .topBarTrailing) { MeetCallButton(calls: calls) }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu(localized("More"), systemImage: "ellipsis.circle") {
            if viewModel.canSearch {
              Button(localized("Search"), systemImage: "magnifyingglass") {
                search = viewModel.makeSearch()
              }
            }
            Button(localized("Call history"), systemImage: "clock") {
              showsCallHistory = true
            }
            if viewModel.canOpenThreads {
              Button(localized("Threads"), systemImage: "bubble.left.and.text.bubble.right") {
                showsThreads = true
              }
            }
            Button(localized("Go to Date"), systemImage: "calendar") { isPickingDate = true }
            Button(localized("Jump to Start"), systemImage: "arrow.up.to.line") {
              Task { await viewModel.jumpToStart() }
            }
            Button(localized("Select Messages"), systemImage: "checkmark.circle") {
              if let last = viewModel.rows.reversed().lazy.compactMap(\.selectableMessage).first {
                viewModel.startSelecting(last)
              }
            }
          }
        }
      }
    }
    .navigationDestination(item: $viewModel.openedThread) { thread in
      RoomScreen(viewModel: thread, meetCalls: meetCalls, callCenter: callCenter)
    }
    .navigationDestination(item: $details) { details in
      RoomDetailsScreen(viewModel: details)
        .environment(calls)
        .modifier(MeetCallPresentation(calls: calls))
    }
    .onChange(of: callCenter.pendingJoinRoomId) { _, pending in
      if pending == viewModel.roomId { details = nil }
    }
    .modifier(
      OpensRequestedSearch(viewModel: viewModel, isRequested: $searchRequest, search: $search)
    )
    .navigationDestination(item: $search) { search in
      RoomSearchScreen(viewModel: search) { eventId in
        self.search = nil
        Task { await viewModel.jump(toEvent: eventId, maxPages: 50) }
      }
    }
    .onReceive(
      NotificationCenter.default.publisher(
        for: UIApplication.didReceiveMemoryWarningNotification)
    ) { _ in
      viewModel.dropEmoteImagesOffScreen()
      viewModel.releaseCoveredTimeline()
    }
    // Cancels the 15 s poll when the scene leaves the foreground (issue #111).
    .task(id: presenceTaskID) {
      guard isSceneActive else { return }
      await viewModel.watchPresence()
    }
    .sheet(isPresented: $isPickingDate) {
      NavigationStack {
        DatePicker(
          localized("Date"), selection: $pickedDate, in: ...Date(), displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .padding()
        .navigationTitle(localized("Go to Date"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(localized("Cancel")) { isPickingDate = false }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(localized("Go")) {
              isPickingDate = false
              let date = pickedDate
              Task { await viewModel.jump(toDate: date) }
            }
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .sheet(isPresented: $showsCallHistory) {
      NavigationStack {
        CallHistoryScreen(records: callCenter.recentCalls())
      }
    }
  }

  private var isSceneActive: Bool { scenePhase == ScenePhase.active }

  private var presenceTaskID: String { "\(viewModel.roomId)-\(isSceneActive)" }

  private var sharedFileSheet: Binding<DownloadedFiles?> {
    Binding(
      get: { viewModel.sharedFiles },
      set: { newValue in
        if newValue == nil {
          viewModel.closeShare()
        } else {
          viewModel.sharedFiles = newValue
        }
      })
  }

  @ViewBuilder private func timeline(screenWidth: CGFloat) -> some View {
    let bubbleWidth = RoomMetrics.bubbleWidth(screenWidth: screenWidth)
    switch viewModel.state {
    case .loading:
      TimelineSkeleton(bubbleWidth: bubbleWidth)
        .padding(.horizontal, RoomMetrics.gutter)
        .padding(.vertical, 8)
    case .failed(let message):
      ContentUnavailableView {
        Label(message, systemImage: "exclamationmark.triangle")
      } description: {
        Text(localized("The chat may still be syncing. Try again in a moment."))
      } actions: {
        Button(localized("Retry")) { viewModel.openOwnTimeline() }
      }
    case .loaded:
      TimelineScroll(
        viewModel: viewModel, bubbleWidth: bubbleWidth,
        columnWidth: RoomMetrics.columnWidth(screenWidth: screenWidth)
      )
      .id(viewModel.timelineEpoch)
    }
  }
}

private struct OpensRequestedSearch: ViewModifier {
  let viewModel: RoomViewModel
  @Binding var isRequested: Bool
  @Binding var search: RoomSearchViewModel?

  func body(content: Content) -> some View {
    content.onChange(of: isRequested, initial: true) { _, requested in
      guard requested else { return }
      isRequested = false
      if search == nil { search = viewModel.makeSearch() }
    }
  }
}
