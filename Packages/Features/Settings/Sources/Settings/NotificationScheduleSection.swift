import DesignSystem
import Domain
import SwiftUI

struct NotificationScheduleSection: View {
  let viewModel: NotificationScheduleViewModel
  @Environment(\.locale) private var locale
  @Environment(\.calendar) private var calendar

  var body: some View {
    Section {
      Toggle(
        isOn: Binding(
          get: { viewModel.draft.enabled }, set: { viewModel.setEnabled($0) })
      ) {
        Label(localized("Notification schedule"), systemImage: "calendar.badge.clock")
      }
      .disabled(viewModel.isSaving)
      if viewModel.draft.enabled {
        weekdays
        time(localized("Start"), minutes: viewModel.draft.start) { viewModel.setStart($0) }
        time(localized("End"), minutes: viewModel.draft.end) { viewModel.setEnd($0) }
      }
      Button(localized("Save")) {
        Task { await viewModel.save() }
      }
      .disabled(!viewModel.canSave)
    } footer: {
      VStack(alignment: .leading, spacing: 4) {
        Text(localized("Notifications arrive only during these hours, on all your devices."))
        if let status = viewModel.status(locale: locale) { Text(status) }
        if let zone = viewModel.otherTimeZone {
          Text(
            localized(
              "These hours were saved for \(zone). Saving will use \(viewModel.deviceTimeZone).")
          )
        }
        if viewModel.showsRemoteChange {
          Text(
            localized("This schedule was changed on another device. Saving will replace it."))
        }
        if let message = viewModel.errorMessage {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
    }
  }

  private var weekdays: some View {
    var named = calendar
    named.locale = locale
    let short = named.veryShortStandaloneWeekdaySymbols
    let full = named.standaloneWeekdaySymbols
    return HStack(spacing: 4) {
      ForEach(NotificationSchedule.weekdays(startingOn: calendar.firstWeekday), id: \.self) { day in
        let isSelected = viewModel.draft.days.contains(day)
        Button {
          viewModel.toggle(day: day)
        } label: {
          Text(short[day % 7])
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(isSelected ? SysColors.primary : SysColors.textSecondary)
            .background(Capsule().fill(SysColors.secondaryContainer).opacity(isSelected ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(full[day % 7])
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    .disabled(viewModel.isSaving)
  }

  private func time(_ title: String, minutes: Int, set: @escaping (Int) -> Void) -> some View {
    DatePicker(
      title,
      selection: Binding(
        get: { Date(timeIntervalSinceReferenceDate: TimeInterval(minutes * 60)) },
        set: { set((Int($0.timeIntervalSinceReferenceDate) / 60 % 1440 + 1440) % 1440) }),
      displayedComponents: .hourAndMinute
    )
    .environment(\.timeZone, .gmt)
    .disabled(viewModel.isSaving)
  }
}
