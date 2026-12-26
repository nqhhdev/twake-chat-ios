import DesignSystem
import Domain
import SwiftUI

struct RoomMeetingsSection: View {
  let viewModel: RoomMeetingsViewModel
  @Environment(MeetCallViewModel.self) private var calls: MeetCallViewModel?

  var body: some View {
    let meetings = viewModel.meetings
    let preview = RoomMeeting.preview(meetings, at: .now)
    Section(localized("Meetings")) {
      ForEach(preview) { RoomMeetingRow(meeting: $0, viewModel: viewModel) }
      if meetings.count > preview.count {
        NavigationLink {
          RoomMeetingsScreen(viewModel: viewModel)
            .environment(calls)
        } label: {
          Text(localized("See all"))
        }
      }
      if viewModel.loadFailed {
        Text(localized("Could not load the meetings.")).foregroundStyle(SysColors.error)
      }
      if let message = viewModel.errorMessage {
        Text(message).foregroundStyle(SysColors.error)
      }
    }
  }
}

struct RoomMeetingsScreen: View {
  let viewModel: RoomMeetingsViewModel

  var body: some View {
    List {
      ForEach(RoomMeeting.ordered(viewModel.meetings, at: .now)) {
        RoomMeetingRow(meeting: $0, viewModel: viewModel)
      }
      if let message = viewModel.errorMessage {
        Text(message).foregroundStyle(SysColors.error)
      }
    }
    .navigationTitle(localized("Meetings"))
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct RoomMeetingRow: View {
  let meeting: RoomMeeting
  let viewModel: RoomMeetingsViewModel
  @State private var calendarDraft: CalendarEventDraft?

  private var title: String { meeting.card?.title ?? localized("Details unavailable") }

  var body: some View {
    row
      .task { await viewModel.refresh(meeting) }
      .calendarEventEditor($calendarDraft)
  }

  private var row: some View {
    HStack(alignment: .top) {
      if let card = meeting.card {
        MeetingCardView(meeting: card)
      } else {
        Label(localized("Details unavailable"), systemImage: "calendar.badge.exclamationmark")
          .textStyle(TextStyles.bodyMedium)
          .foregroundStyle(SysColors.textSecondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if meeting.card != nil || viewModel.canManage {
        Menu {
          if meeting.card != nil {
            Button(localized("Add to Calendar"), systemImage: "calendar") {
              calendarDraft = viewModel.calendarDraft(for: meeting)
            }
          }
          if viewModel.canManage {
            Button(localized("Remove"), systemImage: "trash", role: .destructive) {
              Task { await viewModel.remove(meeting) }
            }
          }
        } label: {
          Image(systemName: "ellipsis")
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(localized("Meeting options for \(title)"))
      }
    }
  }
}
