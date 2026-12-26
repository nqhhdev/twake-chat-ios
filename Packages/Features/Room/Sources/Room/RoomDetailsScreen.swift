import DesignSystem
import Domain
import SwiftUI

/// The chat details page. It shows the view model's state and forwards taps; it holds no logic.
enum NotificationChoice: Hashable {
  case followDefault
  case mode(NotificationMode)
}

public struct RoomDetailsScreen: View {
  @Bindable var viewModel: RoomDetailsViewModel
  @State private var isEditing = false
  @State private var isInviting = false
  @State private var isConfirmingEncryption = false
  @State private var report: ReportFlow?

  public init(viewModel: RoomDetailsViewModel) {
    self.viewModel = viewModel
  }

  private var notificationBinding: Binding<NotificationChoice> {
    Binding {
      if viewModel.followsDefault { return .followDefault }
      return viewModel.notificationMode.map(NotificationChoice.mode) ?? .followDefault
    } set: { choice in
      Task {
        switch choice {
        case .followDefault: await viewModel.setNotificationMode(nil)
        case .mode(let mode): await viewModel.setNotificationMode(mode)
        }
      }
    }
  }

  public var body: some View {
    ScrollViewReader { list in content(list) }
      .background(SysColors.background)
      .navigationTitle(localized("Chat info"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if case .loaded(let details) = viewModel.state, details.canEdit {
          Button(localized("Edit")) { isEditing = true }
        }
      }
      .sheet(isPresented: $isEditing) {
        if case .loaded(let details) = viewModel.state {
          EditRoomSheet(details: details, viewModel: viewModel)
        }
      }
      .sheet(isPresented: $isInviting) {
        if let invitePeople = viewModel.invitePeople {
          invitePeople.view(viewModel.roomId) { Task { await viewModel.load() } }
        }
      }
      .sheet(item: $report) { ReportSheet(flow: $0) }
      .task { await viewModel.load() }
      .task { await viewModel.meetings?.load() }
      .task { await viewModel.followChanges() }
      .task { viewModel.joinRequests?.start() }
      .onDisappear { viewModel.cancelLeaveCheck() }
      .onChange(of: viewModel.isCheckingLeave) { _, isChecking in
        if isChecking {
          AccessibilityNotification.Announcement(localized("Checking before you leave")).post()
        }
      }
  }

  @ViewBuilder private func content(_ list: ScrollViewProxy) -> some View {
    switch viewModel.state {
    case .loading:
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    case .failed(let message):
      ContentUnavailableView(message, systemImage: "exclamationmark.triangle")
    case .loaded(let details):
      List {
        Section {
          VStack(spacing: 8) {
            TwakeAvatar(
              name: details.name, size: 96, pictureID: details.avatar?.source,
              load: details.avatar.map { reference in
                { @Sendable [viewModel] in await viewModel.picture(reference) }
              })
            Text(details.name).textStyle(TextStyles.headlineSmall).multilineTextAlignment(.center)
            if let topic = details.topic {
              Text(topic)
                .textStyle(TextStyles.bodyMedium)
                .foregroundStyle(SysColors.textSecondary)
                .multilineTextAlignment(.center)
            }
          }
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
        }
        Section {
          if let alias = details.alias, !viewModel.publication.showsAddress(for: details) {
            LabeledContent(localized("Address"), value: alias)
          }
          if details.canEnableEncryption {
            Button {
              isConfirmingEncryption = true
            } label: {
              LabeledContent(localized("Encryption")) {
                Text(localized("Turn On")).foregroundStyle(SysColors.primary)
              }
            }
            .foregroundStyle(SysColors.onSurface)
          } else {
            LabeledContent(
              localized("Encryption"),
              value: details.isEncrypted ? localized("Enabled") : localized("Not enabled"))
          }
          if !details.isDirect {
            LabeledContent(
              localized("Visibility"),
              value: details.isPublic ? localized("Public") : localized("Private"))
          }
        }
        if !details.isDirect, details.canChangeAccess, let rule = details.joinRule {
          Section {
            Picker(
              localized("Who can join"),
              selection: Binding(
                get: { rule }, set: { new in Task { await viewModel.setJoinRule(new) } })
            ) {
              Text(localized("Only invited people")).tag(RoomDetails.JoinRule.invite)
              Text(localized("Anyone can ask")).tag(RoomDetails.JoinRule.knock)
              if !details.isEncrypted || rule == .public {
                Text(localized("Anyone")).tag(RoomDetails.JoinRule.public)
              }
            }
          } header: {
            Text(localized("Access"))
          } footer: {
            if details.isEncrypted, rule != .public {
              Text(localized("An encrypted chat cannot be opened to anyone."))
            }
          }
        }
        RoomPublicationSection(viewModel: viewModel.publication, details: details)
        HistoryVisibilitySection(
          viewModel: viewModel, details: details,
          showsAccessHeader: details.isDirect || !details.canChangeAccess || details.joinRule == nil
        )
        SpaceAccessSection(viewModel: viewModel.spaceAccess)
        if let joinRequests = viewModel.joinRequests, joinRequests.showsBanner {
          Section {
            NavigationLink {
              JoinRequestsScreen(viewModel: joinRequests)
            } label: {
              LabeledContent(
                localized("Requests to join"), value: "\(joinRequests.requests.count)")
            }
            .accessibilityLabel(localized("Requests to join"))
            .accessibilityValue(localized("\(joinRequests.requests.count) people want to join"))
          }
        }
        if !details.isDirect, !viewModel.members.isEmpty {
          Section {
            NavigationLink {
              RoomRolesScreen(viewModel: viewModel.rolesModel())
            } label: {
              Label(localized("Roles & permissions"), systemImage: "person.badge.shield.checkmark")
            }
          }
        }
        if details.canBan {
          Section {
            NavigationLink {
              BannedMembersScreen(viewModel: viewModel)
            } label: {
              Label(localized("Banned"), systemImage: "nosign")
            }
          }
        }
        Section(localized("Notifications")) {
          Picker(selection: notificationBinding) {
            Text(localized("Default")).tag(NotificationChoice.followDefault)
            Text(localized("All messages")).tag(NotificationChoice.mode(.allMessages))
            Text(localized("Mentions and keywords")).tag(
              NotificationChoice.mode(.mentionsAndKeywords))
            Text(localized("Mute")).tag(NotificationChoice.mode(.mute))
          } label: {
            Label(
              localized("Notifications"),
              systemImage: viewModel.notificationMode == .mute && !viewModel.followsDefault
                ? "bell.slash" : "bell")
          }
          .disabled(viewModel.notificationMode == nil)
        }
        if let channel = viewModel.channel {
          ChannelSettingsSection(viewModel: viewModel, channel: channel)
        }
        if let meetings = viewModel.meetings, !meetings.meetings.isEmpty {
          RoomMeetingsSection(viewModel: meetings)
        }
        if viewModel.hasContentTabs {
          Section {
            ForEach(RoomContentKind.tabs) { kind in
              // A destination link: this page is itself pushed by `navigationDestination(item:)`, where a value
              // link finds no destination. The tab keeps the first model it is given.
              if let content = viewModel.content(kind) {
                NavigationLink {
                  RoomContentScreen(viewModel: content)
                } label: {
                  Label(kind.title, systemImage: kind.systemImage)
                }
              }
            }
          }
        }
        Section {
          if details.canInvite, viewModel.invitePeople != nil {
            Button {
              isInviting = true
            } label: {
              Label(localized("Add people"), systemImage: "person.badge.plus")
            }
          }
          ForEach(viewModel.filteredMembers) { member in
            NavigationLink {
              MemberProfileScreen(member: member, viewModel: viewModel)
            } label: {
              memberRow(member)
            }
          }
        } header: {
          Text(localized("\(details.joinedMemberCount) members")).id(Self.membersAnchor)
        }
        Section {
          if viewModel.canReportRoom {
            Button(localized("Report chat"), role: .destructive) {
              Task { report = await viewModel.roomReport() }
            }
            .disabled(viewModel.isCheckingLeave)
          }
          Button(localized("Leave chat"), role: .destructive) {
            Task { await viewModel.askToLeave() }
          }
          .disabled(viewModel.isLeaving || viewModel.isCheckingLeave)
          if viewModel.isCheckingLeave {
            ProgressView(localized("Checking before you leave"))
          }
          if let message = viewModel.errorMessage {
            Text(message).foregroundStyle(SysColors.error)
          }
        }
      }
      .task(id: SpaceAccessInputs(details)) { await viewModel.spaceAccess.load(for: details) }
      .task(id: RoomPublicationInputs(details)) { await viewModel.publication.load() }
      .searchable(text: $viewModel.memberQuery, prompt: localized("Search members"))
      .confirmationDialog(
        localized("Turn on encryption?"), isPresented: $isConfirmingEncryption,
        titleVisibility: .visible
      ) {
        Button(localized("Turn On")) { Task { await viewModel.enableEncryption() } }
      } message: {
        Text(
          localized(
            "Messages from now on are end-to-end encrypted. Encryption cannot be turned off."))
      }
      .confirmationDialog(
        localized("Are you sure you want to leave the chat?"),
        isPresented: Binding(
          get: { viewModel.leaveWarning != nil },
          set: { if !$0 { viewModel.leaveWarning = nil } }),
        titleVisibility: .visible, presenting: viewModel.leaveWarning
      ) { warning in
        if warning.canChooseOwner, viewModel.canChooseOwner {
          Button(localized("Choose another owner")) {
            withAnimation { list.scrollTo(Self.membersAnchor, anchor: .top) }
          }
        }
        Button(localized("Leave"), role: .destructive) { Task { await viewModel.leave() } }
      } message: { warning in
        Text(warning.message)
      }
    }
  }
}

extension RoomDetailsScreen {
  private static var membersAnchor: String { "members" }

  /// A member: picture, name and Matrix id, with their role or "Invited" on the trailing side.
  func memberRow(_ member: RoomMember) -> some View {
    HStack(spacing: 12) {
      TwakeAvatar(
        name: member.name, size: 40, pictureID: member.avatar?.source,
        load: member.avatar.map { reference in
          { @Sendable [viewModel] in await viewModel.picture(reference) }
        })
      VStack(alignment: .leading, spacing: 0) {
        Text(member.isOwn ? localized("\(member.name) (you)") : member.name)
          .textStyle(TextStyles.titleMedium)
          .lineLimit(1)
        Text(member.id)
          .textStyle(TextStyles.bodySmall)
          .foregroundStyle(SysColors.textSecondary)
          .lineLimit(1)
      }
      Spacer()
      if member.membership == .invited {
        Text(localized("Invited")).textStyle(TextStyles.labelSmall).foregroundStyle(
          SysColors.textSecondary)
      } else if let role = member.role.label {
        Text(role).textStyle(TextStyles.labelSmall).foregroundStyle(SysColors.textSecondary)
      }
    }
  }
}

private struct SpaceAccessInputs: Equatable {
  let joinRule: RoomDetails.JoinRule?
  let historyVisibility: RoomDetails.HistoryVisibility

  init(_ details: RoomDetails) {
    joinRule = details.joinRule
    historyVisibility = details.historyVisibility
  }
}

/// The room's name and topic, editable, as the Flutter "Edit chat" page; Save sends only what changed.
struct EditRoomSheet: View {
  let viewModel: RoomDetailsViewModel
  @State private var name: String
  @State private var topic: String
  @Environment(\.dismiss) private var dismiss

  init(details: RoomDetails, viewModel: RoomDetailsViewModel) {
    self.viewModel = viewModel
    _name = State(initialValue: details.name)
    _topic = State(initialValue: details.topic ?? "")
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          let avatar = viewModel.loadedAvatar
          PhotosAvatarPicker(
            name: name.isEmpty ? "?" : name, pictureID: avatar?.source,
            load: avatar.map { reference in
              { @Sendable [viewModel] in await viewModel.picture(reference) }
            },
            isWorking: viewModel.isUpdatingPicture,
            onPick: { picture in Task { await viewModel.setPicture(picture) } },
            onRemove: avatar == nil ? nil : { Task { await viewModel.removePicture() } }
          )
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
        }
        Section(localized("Name")) {
          TextField(localized("Name"), text: $name)
        }
        Section(localized("Description")) {
          TextField(localized("Description"), text: $topic, axis: .vertical).lineLimit(2...6)
        }
        if let message = viewModel.errorMessage {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
      .navigationTitle(localized("Edit chat"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(localized("Save")) {
            Task { if await viewModel.save(name: name, topic: topic) { dismiss() } }
          }
          .disabled(viewModel.isSaving)
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

/// The people banned from a chat, each with Unban.
struct BannedMembersScreen: View {
  let viewModel: RoomDetailsViewModel

  var body: some View {
    Group {
      if let banned = viewModel.banned {
        if banned.isEmpty {
          ContentUnavailableView(
            localized("Nobody is banned"), systemImage: "nosign",
            description: Text(localized("People banned from this chat show here.")))
        } else {
          List {
            ForEach(banned) { member in
              HStack(spacing: 12) {
                TwakeAvatar(
                  name: member.name, size: 40, pictureID: member.avatar?.source,
                  load: member.avatar.map { reference in
                    { @Sendable [viewModel] in await viewModel.picture(reference) }
                  })
                VStack(alignment: .leading, spacing: 0) {
                  Text(member.name).lineLimit(1)
                  Text(member.id).font(.footnote).foregroundStyle(SysColors.textSecondary)
                    .lineLimit(1)
                }
                Spacer()
                Button(localized("Unban")) { Task { await viewModel.unban(member) } }
                  .buttonStyle(.bordered)
                  .buttonBorderShape(.capsule)
                  .controlSize(.small)
              }
            }
            if let message = viewModel.errorMessage {
              Text(message).foregroundStyle(SysColors.error)
            }
          }
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .navigationTitle(localized("Banned"))
    .navigationBarTitleDisplayMode(.inline)
    .task { await viewModel.loadBanned() }
  }
}
