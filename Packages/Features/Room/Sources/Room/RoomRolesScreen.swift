import DesignSystem
import Domain
import SwiftUI

struct RoomRolesScreen: View {
  @State private var viewModel: RoomRolesViewModel
  @State private var adding: RoleToAdd?
  @State private var isConfirmingReset = false
  @State private var isConfirmingDiscard = false
  @Environment(\.dismiss) private var dismiss

  init(viewModel: RoomRolesViewModel) {
    _viewModel = State(initialValue: viewModel)
  }

  var body: some View {
    content
      .background(SysColors.background)
      .navigationTitle(localized("Roles & permissions"))
      .navigationBarTitleDisplayMode(.inline)
      .navigationBarBackButtonHidden(viewModel.hasUnsavedChanges)
      .toolbar {
        if viewModel.hasUnsavedChanges {
          ToolbarItem(placement: .topBarLeading) {
            Button(localized("Back"), systemImage: "chevron.backward") {
              isConfirmingDiscard = true
            }
            .confirmationDialog(
              localized("Discard your changes?"), isPresented: $isConfirmingDiscard,
              titleVisibility: .visible
            ) {
              Button(localized("Discard"), role: .destructive) { dismiss() }
            }
          }
        }
        if viewModel.canEdit {
          ToolbarItem(placement: .topBarTrailing) {
            Button(localized("Save")) { Task { await viewModel.save() } }
              .disabled(!viewModel.canSave)
          }
        }
      }
      .task { await viewModel.load() }
  }

  @ViewBuilder private var content: some View {
    switch viewModel.state {
    case .loading:
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    case .failed:
      ContentUnavailableView {
        Label(localized("Could not load the roles."), systemImage: "exclamationmark.triangle")
      } actions: {
        Button(localized("Try again")) { Task { await viewModel.load() } }
      }
    case .loaded(let roles):
      list(roles)
    }
  }

  private func list(_ roles: RoomRoles) -> some View {
    List {
      if let message = viewModel.errorMessage
        ?? viewModel.problem.map({ RoomRolesViewModel.message(for: $0) })
      {
        Section {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
      holderSection(
        localized("Admins"), viewModel.administrators, adds: RoomRoles.administratorLevel,
        addTitle: localized("Add admins"))
      holderSection(
        localized("Moderators"), viewModel.moderators, adds: RoomRoles.moderatorLevel,
        addTitle: localized("Add moderators"))
      if viewModel.canEdit {
        permissions(roles)
      } else {
        Section(localized("Permissions")) {
          ForEach(roles.offeredActions) { action in
            LabeledContent(
              RoomRolesViewModel.title(action), value: levelName(roles.level(action)))
          }
        }
      }
    }
    .disabled(viewModel.isSaving)
    .sheet(item: $adding) { role in
      RoleMemberPicker(
        title: role.title, members: viewModel.candidates(for: role.level)
      ) { viewModel.promote($0, to: role.level) }
    }
    .confirmationDialog(
      localized("Give up your role?"),
      isPresented: Binding(
        get: { viewModel.selfDemotionLevel != nil },
        set: { if !$0 { viewModel.selfDemotionLevel = nil } }),
      titleVisibility: .visible, presenting: viewModel.selfDemotionLevel
    ) { level in
      Button(localized("Give up role"), role: .destructive) {
        viewModel.confirmSelfDemotion(level)
      }
    } message: { _ in
      Text(localized("Once saved, you cannot undo this on your own."))
    }
    .alert(
      localized("Changed by someone else"),
      isPresented: Binding(get: { !viewModel.conflicts.isEmpty }, set: { _ in })
    ) {
      Button(localized("Use my choices")) { Task { await viewModel.keepMine() } }
      Button(localized("Keep theirs"), role: .cancel) { viewModel.keepTheirs() }
    } message: {
      Text(conflictSummary(viewModel.conflicts))
    }
  }

  private func holderSection(
    _ title: String, _ holders: [RoomRolesViewModel.Holder], adds level: Int64, addTitle: String
  ) -> some View {
    Section {
      ForEach(holders) { holder in
        holderRow(holder)
      }
      if holders.isEmpty {
        Text(localized("Nobody yet")).foregroundStyle(SysColors.textSecondary)
      }
      if viewModel.canEdit, !viewModel.candidates(for: level).isEmpty {
        Button {
          adding = RoleToAdd(level: level, title: addTitle)
        } label: {
          Label(addTitle, systemImage: "person.badge.plus")
        }
      }
    } header: {
      Text(title)
    } footer: {
      if level == RoomRoles.administratorLevel, viewModel.promotesToOwnLevel {
        Text(localized("You cannot change the role of people at your own level."))
      }
    }
  }

  private func holderRow(_ holder: RoomRolesViewModel.Holder) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(holder.member.isOwn ? localized("\(holder.member.name) (you)") : holder.member.name)
        .textStyle(TextStyles.titleMedium)
      Text(holder.member.id)
        .textStyle(TextStyles.bodySmall)
        .foregroundStyle(SysColors.textSecondary)
      if let note = note(holder.level) {
        Text(note).textStyle(TextStyles.labelSmall).foregroundStyle(SysColors.textSecondary)
      }
    }
    .accessibilityElement(children: .combine)
    .swipeActions {
      if holder.canChange {
        Button(localized("Make member")) {
          viewModel.demote(holder.member.id, to: RoomRoles.everyoneLevel)
        }
        .tint(SysColors.error)
        if holder.level >= RoomRoles.administratorLevel {
          Button(localized("Make moderator")) {
            viewModel.demote(holder.member.id, to: RoomRoles.moderatorLevel)
          }
        }
      }
    }
  }

  private func note(_ level: Int64) -> String? {
    switch level {
    case RoomRoles.creatorLevel: localized("Created the chat")
    case RoomRoles.moderatorLevel, RoomRoles.administratorLevel: nil
    default: levelName(level)
    }
  }

  private func permissions(_ roles: RoomRoles) -> some View {
    Section {
      ForEach(roles.offeredActions) { action in
        let target = RoomRolesChange.Target.action(action)
        Picker(
          RoomRolesViewModel.title(action),
          selection: Binding(
            get: { viewModel.level(target) }, set: { viewModel.set($0, for: target) })
        ) {
          ForEach(viewModel.options(for: target), id: \.self) { level in
            Text(levelName(level)).tag(level)
          }
        }
        .disabled(!roles.canChange(target))
      }
      Button(localized("Reset to defaults")) { isConfirmingReset = true }
        .disabled(viewModel.resetPlan().changes.isEmpty)
        .confirmationDialog(
          localized("Reset to defaults?"), isPresented: $isConfirmingReset,
          titleVisibility: .visible
        ) {
          Button(localized("Reset")) { viewModel.reset() }
        } message: {
          Text(resetSummary(viewModel.resetPlan()))
        }
    } header: {
      Text(localized("Permissions"))
    } footer: {
      VStack(alignment: .leading, spacing: 8) {
        if !viewModel.sendingNotes.isEmpty {
          Text(viewModel.sendingNotes.joined(separator: " "))
        }
        let skipped = viewModel.resetPlan().skipped
        if !skipped.isEmpty {
          Text(
            localized(
              "Reset cannot change these, they need a higher role: \(skipped.map { RoomRolesViewModel.title($0) }.formatted())"
            ))
        }
      }
    }
  }

  private func levelName(_ level: Int64) -> String {
    switch level {
    case RoomRoles.everyoneLevel: localized("Everyone")
    case RoomRoles.moderatorLevel: localized("Moderators")
    case RoomRoles.administratorLevel: localized("Admins")
    default: localized("Custom (\(Int(clamping: level)))")
    }
  }

  private func line(_ change: RoomRolesChange) -> String {
    let subject = viewModel.name(of: change.target)
    return localized("\(subject): now \(levelName(change.from)), yours \(levelName(change.to))")
  }

  private func conflictSummary(_ conflicts: [RoomRolesChange]) -> String {
    conflicts.map { line($0) }.joined(separator: "\n")
  }

  private func resetSummary(_ plan: RoomRolesViewModel.ResetPlan) -> String {
    var lines = plan.changes.map { change -> String in
      guard case .action(let action) = change.target else { return "" }
      return localized("\(RoomRolesViewModel.title(action)): \(levelName(change.to))")
    }
    if !plan.skipped.isEmpty {
      lines.append(
        localized(
          "Reset cannot change these, they need a higher role: \(plan.skipped.map { RoomRolesViewModel.title($0) }.formatted())"
        ))
    }
    lines.append(localized("Members keep their roles. Nothing is saved until you tap Save."))
    return lines.joined(separator: "\n")
  }
}

private struct RoleToAdd: Identifiable {
  let level: Int64
  let title: String
  var id: Int64 { level }
}

private struct RoleMemberPicker: View {
  let title: String
  let members: [RoomMember]
  let add: (Set<String>) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var selected: Set<String> = []
  @State private var query = ""

  private var shown: [RoomMember] {
    guard !query.isEmpty else { return members }
    return members.filter {
      $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
    }
  }

  var body: some View {
    NavigationStack {
      List(shown) { member in
        Button {
          selected.formSymmetricDifference([member.id])
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 0) {
              Text(member.name).textStyle(TextStyles.titleMedium)
              Text(member.id)
                .textStyle(TextStyles.bodySmall)
                .foregroundStyle(SysColors.textSecondary)
            }
            Spacer()
            if selected.contains(member.id) {
              Image(systemName: "checkmark")
                .foregroundStyle(SysColors.primary)
                .accessibilityHidden(true)
            }
          }
        }
        .foregroundStyle(SysColors.onSurface)
        .accessibilityAddTraits(selected.contains(member.id) ? .isSelected : [])
      }
      .searchable(text: $query, prompt: localized("Search members"))
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(localized("Add")) {
            add(selected)
            dismiss()
          }
          .disabled(selected.isEmpty)
        }
      }
    }
  }
}
