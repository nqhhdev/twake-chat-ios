import DesignSystem
import SwiftUI

struct CallHistoryScreen: View {
  let records: [CallHistoryRecord]

  var body: some View {
    let days = CallHistoryGrouping.days(records)
    Group {
      if days.isEmpty {
        ContentUnavailableView(localized("No recent calls"), systemImage: "phone")
      } else {
        List {
          ForEach(days) { day in
            Section(RoomViewModel.dayTitle(day.day)) {
              ForEach(day.groups) { group in
                row(group)
              }
            }
          }
        }
      }
    }
    .navigationTitle(localized("Call history"))
    .navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier("room.callHistory")
  }

  private func row(_ group: CallHistoryGroup) -> some View {
    HStack(spacing: 12) {
      Image(systemName: CallHistoryRowText.symbol(group.latest.outcome))
        .foregroundStyle(tone(group.latest.outcome))
        .frame(width: 28)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 8) {
          Text(group.title)
            .textStyle(TextStyles.titleSmall)
            .foregroundStyle(SysColors.onSurface)
            .lineLimit(1)
          if group.count > 1 {
            Text(localized("\(group.count) calls"))
              .textStyle(TextStyles.labelSmall)
              .foregroundStyle(SysColors.textSecondary)
          }
        }
        Text(CallHistoryRowText.detail(group.latest))
          .textStyle(TextStyles.bodySmall)
          .foregroundStyle(SysColors.textSecondary)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      Text(group.latest.endedAt.formatted(date: .omitted, time: .shortened))
        .textStyle(TextStyles.labelSmall)
        .foregroundStyle(SysColors.textSecondary)
    }
    .accessibilityElement(children: .combine)
  }

  private func tone(_ outcome: CallHistoryOutcome) -> ColorToken {
    switch outcome {
    case .missed, .declined: SysColors.error
    case .outgoing, .incoming: SysColors.textSecondary
    }
  }
}
