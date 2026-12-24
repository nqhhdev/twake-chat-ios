import DesignSystem
import Domain
import SwiftUI

struct ForwardSheet: View {
  @State private var model: ForwardViewModel
  @State private var query = ""
  @Environment(\.dismiss) private var dismiss

  init(messages: [TimelineMessage], viewModel: RoomViewModel) {
    _model = State(initialValue: ForwardViewModel(messages: messages, room: viewModel))
  }

  private var rooms: [RoomSummary] {
    let text = query.trimmingCharacters(in: .whitespaces)
    let all = model.targets
    return text.isEmpty ? all : all.filter { TextMatch.contains($0.name, query: text) }
  }

  var body: some View {
    NavigationStack {
      Group {
        if model.phase == .picking { picker } else { results }
      }
      .twakeTitle(localized("Forward to"))
      .toolbar { closeButton }
      .safeAreaInset(edge: .bottom) { bottomBar }
    }
    .presentationDetents([.medium, .large])
    .interactiveDismissDisabled(model.phase == .sending)
    .onChange(of: model.selected.count) { _, count in
      AccessibilityNotification.Announcement(localized("\(count) chats selected")).post()
    }
    .onChange(of: model.phase) { _, phase in
      if model.isComplete {
        dismiss()
      } else if phase == .finished {
        AccessibilityNotification.Announcement(
          model.selected.map { "\($0.name): \(model.summary(of: $0))" }.joined(separator: " ")
        ).post()
      }
    }
  }

  private var picker: some View {
    List(rooms) { room in
      let isSelected = model.isSelected(room)
      Button {
        model.toggle(room)
      } label: {
        HStack(spacing: 12) {
          row(room)
          Spacer(minLength: 8)
          Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(isSelected ? SysColors.primary : SysColors.textSecondary)
            .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(model.isFull && !isSelected)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    .overlay {
      if rooms.isEmpty { ContentUnavailableView.search(text: query) }
    }
    .searchable(
      text: $query, placement: .navigationBarDrawer(displayMode: .always),
      prompt: localized("Search"))
  }

  private var results: some View {
    List(model.selected) { room in
      row(room, detail: model.summary(of: room))
        .accessibilityElement(children: .combine)
    }
  }

  private func row(_ room: RoomSummary, detail: String? = nil) -> some View {
    HStack(spacing: 12) {
      TwakeAvatar(name: room.name, size: 40)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(room.name).textStyle(TextStyles.titleMedium).foregroundStyle(SysColors.onSurface)
          .lineLimit(2)
        if let detail {
          Text(detail).font(.footnote).foregroundStyle(SysColors.textSecondary)
        }
      }
    }
  }

  @ToolbarContentBuilder private var closeButton: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button(model.phase == .finished ? localized("Done") : localized("Cancel")) { dismiss() }
        .disabled(model.phase == .sending)
    }
  }

  @ViewBuilder private var bottomBar: some View {
    VStack(spacing: 8) {
      if model.phase == .picking, model.isFull {
        Text(localized("You can forward to \(ForwardViewModel.limit) chats at once."))
          .font(.footnote)
          .foregroundStyle(SysColors.textSecondary)
      }
      if model.phase == .picking, !model.selected.isEmpty {
        action(localized("Send (\(model.selected.count))"))
      } else if model.canRetry {
        action(localized("Try again"))
      }
    }
    .padding(.horizontal, 16)
    .padding(.bottom, 8)
  }

  private func action(_ title: String) -> some View {
    Button {
      Task { await model.send() }
    } label: {
      Text(title).frame(maxWidth: .infinity)
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.large)
  }
}
