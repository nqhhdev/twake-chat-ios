import DesignSystem
import Domain
import SwiftUI

private struct ScheduleWatch: Hashable {
  let userId: String
  let isActive: Bool
}

struct NotificationSettingsScreen: View {
  let viewModel: SettingsViewModel
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    List {
      Section {
        Toggle(
          isOn: Binding(
            get: { viewModel.doNotDisturb },
            set: { on in Task { await viewModel.setDoNotDisturb(on) } })
        ) {
          Label(localized("Do Not Disturb"), systemImage: "moon.fill")
        }
        .tint(.indigo)
      } footer: {
        Text(localized("No notifications on any of your devices until you turn it off."))
      }
      modePicker(localized("Direct Chats"), selection: viewModel.directMode, isDirect: true)
      modePicker(localized("Group chats"), selection: viewModel.groupMode, isDirect: false)
      if let schedule = viewModel.notificationSchedule, schedule.isAvailable {
        NotificationScheduleSection(viewModel: schedule)
      }
      if let lead = viewModel.meetingReminderLead {
        meetingReminderPicker(lead)
      }
      if let message = viewModel.errorMessage {
        Section { Text(message).foregroundStyle(SysColors.error) }
      }
    }
    .twakeTitle(localized("Notifications"))
    .task(id: ScheduleWatch(userId: viewModel.userId, isActive: scenePhase == .active)) {
      await viewModel.notificationSchedule?.run(isActive: scenePhase == .active)
    }
  }

  private func meetingReminderPicker(_ lead: MeetingReminderLead) -> some View {
    Section {
      Picker(
        selection: Binding(
          get: { lead },
          set: { choice in Task { await viewModel.setMeetingReminderLead(choice) } })
      ) {
        ForEach(MeetingReminderLead.allCases, id: \.self) { choice in
          Text(SettingsViewModel.title(of: choice)).tag(choice)
        }
      } label: {
        Text(localized("Meeting reminders"))
      }
    } footer: {
      Text(
        localized(
          "Reminds you before meetings you are invited to, in chats opened on this device."))
    }
  }

  private func modePicker(_ title: String, selection: NotificationMode, isDirect: Bool) -> some View
  {
    Section(title) {
      ForEach(NotificationMode.allCases, id: \.self) { mode in
        Button {
          Task { await viewModel.setNotificationMode(mode, isDirect: isDirect) }
        } label: {
          HStack {
            Text(SettingsViewModel.title(of: mode)).foregroundStyle(SysColors.onSurface)
            Spacer()
            if mode == selection {
              Image(systemName: "checkmark").foregroundStyle(SysColors.primary).transition(.scale)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: selection)
    .sensoryFeedback(.selection, trigger: selection)
  }
}
