import DesignSystem
import Domain
import SwiftUI

/// The search field and results shared by the new chat sheet and the Contacts tab.
struct PeopleSearchList: View {
  @Bindable var viewModel: PeopleSearchViewModel
  var phoneContacts: PhoneContactsViewModel?
  var twakeContacts: TwakeContactsViewModel?
  var caller: PersonCaller?
  @State private var callsAvailable = false

  private var availableCaller: PersonCaller? { callsAvailable ? caller : nil }

  var body: some View {
    list
      .task { callsAvailable = await caller?.isAvailable() ?? false }
      .sheet(
        isPresented: Binding(
          get: { viewModel.consent != nil }, set: { if !$0 { viewModel.declineConsent() } })
      ) {
        if let consent = viewModel.consent {
          IdentityConsentSheet(
            consent: consent, onAccept: { Task { await viewModel.acceptConsent() } },
            onDecline: { viewModel.declineConsent() })
        }
      }
      .sheet(
        isPresented: Binding(
          get: { viewModel.draftChat != nil }, set: { if !$0 { viewModel.discardDraft() } })
      ) {
        if let person = viewModel.draftChat {
          DraftChatScreen(person: person, viewModel: viewModel)
        }
      }
  }

  private var list: some View {
    List {
      if viewModel.mode != .direct,
        !viewModel.selected.isEmpty || !viewModel.selectedAddresses.isEmpty
      {
        Section(localized("Selected users")) {
          ScrollView(.horizontal) {
            HStack(spacing: 12) {
              ForEach(viewModel.selectedAddresses) { address in
                VStack(spacing: 4) {
                  AddressAvatar(address: address, size: 44)
                    .overlay(alignment: .topTrailing) {
                      Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SysColors.textSecondary)
                        .background(Circle().fill(.white))
                    }
                  Text(address.address).textStyle(TextStyles.labelSmall).lineLimit(1)
                    .frame(width: 56)
                }
                .onTapGesture { Task { await viewModel.tap(address) } }
                .transition(.scale.combined(with: .opacity))
              }
              ForEach(viewModel.selected) { person in
                VStack(spacing: 4) {
                  TwakeAvatar(name: person.name, size: 44)
                    .overlay(alignment: .topTrailing) {
                      Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SysColors.textSecondary)
                        .background(Circle().fill(.white))
                    }
                  Text(person.name).textStyle(TextStyles.labelSmall).lineLimit(1).frame(width: 56)
                }
                .onTapGesture { Task { await viewModel.tap(person) } }
                .transition(.scale.combined(with: .opacity))
              }
            }
            .padding(.vertical, 4)
          }
          .scrollIndicators(.hidden)
        }
      }
      Section {
        ForEach(viewModel.results) { person in
          Button {
            Task { await viewModel.tap(person) }
          } label: {
            HStack(spacing: 12) {
              TwakeAvatar(name: person.name, size: 40)
              VStack(alignment: .leading, spacing: 0) {
                Text(person.name).textStyle(TextStyles.titleMedium).foregroundStyle(
                  SysColors.onSurface
                )
                .lineLimit(1)
                Text(person.id).textStyle(TextStyles.bodySmall).foregroundStyle(
                  SysColors.textSecondary
                )
                .lineLimit(1)
              }
              Spacer()
              if viewModel.mode != .direct {
                Image(systemName: viewModel.isSelected(person) ? "checkmark.circle.fill" : "circle")
                  .foregroundStyle(
                    viewModel.isSelected(person) ? SysColors.primary : SysColors.outline
                  )
                  .contentTransition(.symbolEffect(.replace))
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier(A11yIdentifiers.newChat.person(person.id))
          .modifier(
            ContactCallMenu(person: person, search: viewModel, caller: availableCaller))
        }
      } footer: {
        if viewModel.query.isEmpty {
          Text(
            viewModel.offersAddressInvites
              ? localized("Search for people by name, Matrix ID, e-mail or phone number.")
              : localized("Search for people by name or Matrix ID, such as @alice:example.org."))
        } else if viewModel.results.isEmpty, viewModel.typedAddress == nil,
          !viewModel.isSearching
        {
          Text(localized("No results found"))
        }
      }
      if let address = viewModel.typedAddress {
        Section {
          Button {
            Task { await viewModel.tap(address) }
          } label: {
            HStack(spacing: 12) {
              AddressAvatar(address: address, size: 40)
              VStack(alignment: .leading, spacing: 0) {
                Text(address.address).textStyle(TextStyles.titleMedium)
                  .foregroundStyle(SysColors.onSurface).lineLimit(1)
                Text(
                  address.kind == .email
                    ? localized("Invite by e-mail") : localized("Invite by text message")
                )
                .textStyle(TextStyles.bodySmall).foregroundStyle(SysColors.textSecondary)
              }
              Spacer()
              if viewModel.mode != .direct {
                Image(
                  systemName: viewModel.isSelected(address) ? "checkmark.circle.fill" : "circle"
                )
                .foregroundStyle(
                  viewModel.isSelected(address) ? SysColors.primary : SysColors.outline
                )
                .contentTransition(.symbolEffect(.replace))
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        } footer: {
          Text(localized("No account yet? They get an invitation and join you once they sign up."))
        }
        .transition(.opacity)
      }
      if let twakeContacts, viewModel.mode == .direct {
        AddressBookSection(
          contacts: twakeContacts, search: viewModel, caller: availableCaller)
        if let message = twakeContacts.errorMessage {
          Section { Text(message).foregroundStyle(SysColors.error) }
        }
      }
      if let phoneContacts, viewModel.mode == .direct {
        PhoneContactsSections(
          contacts: phoneContacts, search: viewModel, twake: twakeContacts,
          caller: availableCaller)
      }
      if let message = viewModel.errorMessage {
        Section { Text(message).foregroundStyle(SysColors.error) }
      }
    }
    .searchable(
      text: $viewModel.query, placement: .navigationBarDrawer(displayMode: .always),
      prompt: localized("Search")
    )
    .textInputAutocapitalization(.never)
    .autocorrectionDisabled()
    .onSubmit(of: .search) { Task { await viewModel.search() } }
    .overlay {
      if viewModel.isSearching || viewModel.isCreating { ProgressView() }
    }
    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: viewModel.selected)
    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: viewModel.selectedAddresses)
    .animation(.easeInOut(duration: 0.2), value: viewModel.results)
    .animation(.easeInOut(duration: 0.2), value: viewModel.typedAddress)
    .sensoryFeedback(.selection, trigger: viewModel.selected)
    .sensoryFeedback(.selection, trigger: viewModel.selectedAddresses)
  }
}

/// The new chat sheet: New direct message or New Group Chat; a group also takes a name.
public struct NewChatScreen: View {
  @Bindable var viewModel: PeopleSearchViewModel
  @Environment(\.dismiss) private var dismiss

  public init(viewModel: PeopleSearchViewModel) {
    self.viewModel = viewModel
  }

  public var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker(
          localized("Kind"),
          selection: Binding(get: { viewModel.mode }, set: { viewModel.switchMode($0) })
        ) {
          Text(localized("Direct")).tag(PeopleSearchViewModel.Mode.direct)
          Text(localized("Group")).tag(PeopleSearchViewModel.Mode.group)
          Text(localized("Broadcast")).tag(PeopleSearchViewModel.Mode.broadcast)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        if viewModel.mode == .group {
          TextField(localized("Group name"), text: $viewModel.groupName)
            .accessibilityIdentifier(A11yIdentifiers.newChat.groupName)
            .textStyle(TextStyles.bodyLarge)
            .padding(12)
            .background(SysColors.surface, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 16)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        if viewModel.mode == .group, viewModel.offersPublicGroup {
          VStack(alignment: .leading, spacing: 4) {
            Toggle(localized("Public group"), isOn: $viewModel.isPublicGroup)
              .textStyle(TextStyles.bodyLarge)
              .disabled(viewModel.isCreating)
            Text(
              viewModel.publicGroupOption?.federates == true
                ? localized("Anyone can find and join. Messages are not end-to-end encrypted.")
                : localized(
                  "Anyone on this server can find and join. People from other servers cannot. Messages are not end-to-end encrypted."
                )
            )
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(SysColors.textSecondary)
            if !viewModel.peopleWhoCannotJoin.isEmpty {
              let names = viewModel.peopleWhoCannotJoin.map(\.name).formatted(.list(type: .and))
              Text(
                localized(
                  "\(names) cannot join: this group is closed to other servers. Remove them or turn off Public group."
                )
              )
              .textStyle(TextStyles.bodySmall)
              .foregroundStyle(SysColors.error)
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, 8)
        }
        if viewModel.mode == .broadcast {
          BroadcastForm(viewModel: viewModel)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        PeopleSearchList(viewModel: viewModel)
      }
      .animation(.spring(response: 0.35, dampingFraction: 0.85), value: viewModel.mode)
      .background(SysColors.background)
      .task { await viewModel.loadPublicGroupOption() }
      .twakeTitle(localized("New chat"))
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
        if viewModel.mode == .group {
          ToolbarItem(placement: .confirmationAction) {
            Button(localized("Create")) { Task { await viewModel.createGroup() } }
              .disabled(!viewModel.canCreateGroup)
              .accessibilityIdentifier(A11yIdentifiers.newChat.create)
          }
        }
        if viewModel.mode == .broadcast {
          ToolbarItem(placement: .confirmationAction) {
            Button(localized("Create")) { Task { await viewModel.createBroadcast() } }
              .disabled(!viewModel.canCreateBroadcast)
          }
        }
      }
    }
  }
}

/// The Contacts tab: search the homeserver's people; a tap opens the direct chat.
public struct ContactsScreen: View {
  let viewModel: PeopleSearchViewModel
  let phoneContacts: PhoneContactsViewModel?
  let twakeContacts: TwakeContactsViewModel?
  @State private var isAddingContact = false
  private let caller: PersonCaller?

  public init(
    viewModel: PeopleSearchViewModel, phoneContacts: PhoneContactsViewModel? = nil,
    twakeContacts: TwakeContactsViewModel? = nil, caller: PersonCaller? = nil
  ) {
    self.caller = caller
    self.viewModel = viewModel
    self.phoneContacts = phoneContacts
    self.twakeContacts = twakeContacts
  }

  public var body: some View {
    PeopleSearchList(
      viewModel: viewModel, phoneContacts: phoneContacts, twakeContacts: twakeContacts,
      caller: caller
    )
    .refreshable { await phoneContacts?.refresh() }
    .onDisappear { viewModel.cancelCall() }
    .scrollContentBackground(.hidden)
    .background(SysColors.background)
    .twakeTitle(localized("Contacts"))
    .toolbar {
      if let twakeContacts {
        TwakeContactsToolbar(contacts: twakeContacts, isAdding: $isAddingContact)
      }
    }
    .sheet(isPresented: $isAddingContact) {
      if let twakeContacts { AddressBookContactSheet(contacts: twakeContacts) }
    }
    .task {
      async let phone: Void? = phoneContacts?.load()
      async let twake: Void? = twakeContacts?.load()
      _ = await (phone, twake)
    }
  }
}

/// People to invite into a room, as the Flutter "Add members" page: search, pick, then Invite. It closes once they are
/// invited.
public struct InviteScreen: View {
  @Bindable var viewModel: PeopleSearchViewModel
  @Environment(\.dismiss) private var dismiss

  public init(viewModel: PeopleSearchViewModel) {
    self.viewModel = viewModel
  }

  public var body: some View {
    NavigationStack {
      PeopleSearchList(viewModel: viewModel)
        .navigationTitle(localized("Add people"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(localized("Cancel")) { dismiss() }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(localized("Invite")) { Task { await viewModel.inviteSelected() } }
              .disabled(
                (viewModel.selected.isEmpty && viewModel.selectedAddresses.isEmpty)
                  || viewModel.isCreating)
          }
        }
        .onChange(of: viewModel.didInvite) { _, invited in if invited { dismiss() } }
    }
  }
}

/// The Broadcast of the new chat sheet (web D90): name, description, who follows (fixed once created), its address
/// when open, and whether followers react. The people picked below are invited to follow.
struct BroadcastForm: View {
  @Bindable var viewModel: PeopleSearchViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField(localized("Broadcast name"), text: $viewModel.broadcast.name)
        .textStyle(TextStyles.bodyLarge)
        .padding(12)
        .background(SysColors.surface, in: .rect(cornerRadius: 12))
      TextField(
        localized("Description (optional)"), text: $viewModel.broadcast.topic, axis: .vertical
      )
      .lineLimit(1...3)
      .textStyle(TextStyles.bodyMedium)
      .padding(12)
      .background(SysColors.surface, in: .rect(cornerRadius: 12))
      Picker(localized("Who follows"), selection: $viewModel.broadcast.access) {
        Label(localized("Anyone"), systemImage: "globe").tag(BroadcastDraft.Access.open)
        Label(localized("On approval"), systemImage: "hand.raised").tag(
          BroadcastDraft.Access.approval)
        Label(localized("Invited people"), systemImage: "envelope").tag(
          BroadcastDraft.Access.invitation)
      }
      .pickerStyle(.menu)
      if viewModel.broadcast.access == .open {
        HStack(spacing: 2) {
          Text(verbatim: "#").foregroundStyle(SysColors.textSecondary)
          TextField(
            localized("address"),
            text: Binding(
              get: { viewModel.broadcast.slug },
              set: {
                viewModel.isSlugEdited = true
                viewModel.broadcast.slug = $0.lowercased()
              })
          )
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        }
        .textStyle(TextStyles.bodyMedium)
        .padding(12)
        .background(SysColors.surface, in: .rect(cornerRadius: 12))
        .overlay(
          RoundedRectangle(cornerRadius: 12).strokeBorder(
            SysColors.error.opacity(
              viewModel.broadcast.slug.isEmpty
                || BroadcastDraft.isValidSlug(viewModel.broadcast.slug)
                ? 0 : 0.8))
        )
        .transition(.move(edge: .top).combined(with: .opacity))
      }
      Toggle(localized("Followers can react"), isOn: $viewModel.broadcast.allowsReactions)
      Text(footer)
        .textStyle(TextStyles.labelSmall)
        .foregroundStyle(SysColors.textSecondary)
        .contentTransition(.opacity)
    }
    .padding(.horizontal, 16)
    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: viewModel.broadcast.access)
  }

  private var footer: String {
    let posting = localized("Only you and moderators post.")
    switch viewModel.broadcast.access {
    case .open: return localized("\(posting) Listed in the server's directory; anyone can read it.")
    case .approval: return localized("\(posting) Listed in the directory; you approve who follows.")
    case .invitation: return localized("\(posting) Only the people you invite follow it.")
    }
  }
}

/// A chat with someone new, before it exists (Flutter `chat_draft`): the person, an invitation to write, and a
/// composer. Sending the first message creates the chat; Cancel creates nothing.
public struct DraftChatScreen: View {
  let person: Person
  @Bindable var viewModel: PeopleSearchViewModel
  @FocusState private var isWriting: Bool
  @Environment(\.dismiss) private var dismiss

  public init(person: Person, viewModel: PeopleSearchViewModel) {
    self.person = person
    self.viewModel = viewModel
  }

  public var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Spacer()
        VStack(spacing: 8) {
          TwakeAvatar(name: person.name, size: 72)
          Text(person.name).textStyle(TextStyles.titleMedium).lineLimit(1)
          Text(localized("No message here yet")).textStyle(TextStyles.bodyMedium)
          Text(localized("Send a message to start the conversation"))
            .textStyle(TextStyles.bodyMedium)
            .foregroundStyle(SysColors.textSecondary)
            .multilineTextAlignment(.center)
        }
        .padding(24)
        Spacer()
        if let message = viewModel.errorMessage {
          Text(message)
            .textStyle(TextStyles.bodySmall)
            .foregroundStyle(.red)
            .padding(.horizontal, 16)
        }
        HStack(alignment: .bottom, spacing: 8) {
          TextField(localized("Type a message"), text: $viewModel.draftText, axis: .vertical)
            .lineLimit(1...5)
            .focused($isWriting)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(SysColors.surface, in: .rect(cornerRadius: 20))
          Button {
            Task { await viewModel.sendDraft() }
          } label: {
            if viewModel.isCreating {
              ProgressView()
            } else {
              Image(systemName: "paperplane.fill")
            }
          }
          .frame(width: 40, height: 40)
          .disabled(!viewModel.canSendDraft)
          .accessibilityLabel(localized("Send"))
        }
        .padding(12)
      }
      .background(SysColors.background)
      .navigationTitle(person.name)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) {
            viewModel.discardDraft()
            dismiss()
          }
        }
      }
      .onAppear { isWriting = true }
    }
  }
}
