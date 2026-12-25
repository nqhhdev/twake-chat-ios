import DesignSystem
import Domain
import SwiftUI

struct HistoryVisibilitySection: View {
  let viewModel: RoomDetailsViewModel
  let details: RoomDetails
  let showsAccessHeader: Bool

  var body: some View {
    if !details.isDirect, let shown = viewModel.shownHistory {
      if case .unknown(let value) = shown {
        section {
          LabeledContent(localized("Who can read history"), value: value)
        } footer: {
          Text(localized("This setting was made in another app and cannot be changed here."))
        }
      } else if details.canChangeHistoryVisibility {
        section {
          picker(shown)
        } footer: {
          footer(shown)
        }
      }
    }
  }

  private func section(
    @ViewBuilder content: () -> some View, @ViewBuilder footer: () -> some View
  ) -> some View {
    let rows = content()
    let notes = footer()
    return Section {
      rows
    } header: {
      if showsAccessHeader { Text(localized("Access")) }
    } footer: {
      notes
    }
  }

  private func picker(_ shown: RoomDetails.HistoryVisibility) -> some View {
    Picker(
      localized("Who can read history"),
      selection: Binding(
        get: { shown }, set: { new in Task { await viewModel.chooseHistory(new) } })
    ) {
      ForEach(Self.choices(isEncrypted: details.isEncrypted, current: shown), id: \.self) {
        Text(Self.label($0)).tag($0)
      }
    }
    .disabled(viewModel.isChangingHistory)
    .confirmationDialog(
      localized("Open the history to more people?"),
      isPresented: Binding(
        get: { viewModel.historyToConfirm != nil },
        set: { if !$0 { viewModel.historyToConfirm = nil } }),
      titleVisibility: .visible, presenting: viewModel.historyToConfirm
    ) { choice in
      Button(Self.label(choice)) { Task { await viewModel.confirmHistory(choice) } }
    } message: { choice in
      Text(
        Self.explanation(choice, isEncrypted: details.isEncrypted) + " "
          + localized("Messages already sent keep who could read them."))
    }
  }

  private func footer(_ shown: RoomDetails.HistoryVisibility) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(Self.explanation(shown, isEncrypted: details.isEncrypted))
      Text(
        details.isEncrypted
          ? localized(
            "A change does not let anyone read older messages they could not read before.")
          : localized("A change applies to new messages only."))
      if let message = viewModel.historyError {
        Text(message).foregroundStyle(SysColors.error)
      }
    }
    .onChange(of: viewModel.historyError) { _, message in
      if let message { AccessibilityNotification.Announcement(message).post() }
    }
  }

  static func choices(isEncrypted: Bool, current: RoomDetails.HistoryVisibility)
    -> [RoomDetails.HistoryVisibility]
  {
    let all: [RoomDetails.HistoryVisibility] = [.joined, .invited, .shared, .worldReadable]
    return all.filter { !isEncrypted || $0 != .worldReadable || current == .worldReadable }
  }

  static func label(_ visibility: RoomDetails.HistoryVisibility) -> String {
    switch visibility {
    case .joined: localized("Since they joined")
    case .invited: localized("Since they were invited")
    case .shared: localized("All members")
    case .worldReadable: localized("Anyone")
    case .unknown(let value): value
    }
  }

  static func explanation(_ visibility: RoomDetails.HistoryVisibility, isEncrypted: Bool) -> String
  {
    switch visibility {
    case .joined:
      return localized("New members see messages sent from the moment they join.")
    case .invited:
      return localized("New members see messages sent from the moment they are invited.")
    case .shared:
      return isEncrypted
        ? localized(
          "New members are allowed to see earlier messages, but encrypted ones can stay unreadable to them."
        )
        : localized("New members see the earlier messages of this chat.")
    case .worldReadable:
      return localized("Anyone can read the history, even without joining.")
    case .unknown:
      return ""
    }
  }
}
