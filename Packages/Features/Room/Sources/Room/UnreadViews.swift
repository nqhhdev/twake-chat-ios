import DesignSystem
import SwiftUI

final class VisibleRows {
  var frames: [String: CGRect] = [:]
  var viewport = CGRect.zero
  var order: [String: Int] = [:]
  private var lastShownId: String?

  func disappeared(_ rowId: String) {
    frames[rowId] = nil
  }

  func shownRows() -> [String] {
    frames.filter { isOnScreen($0.key) }.sorted { $0.value.minY < $1.value.minY }.map(\.key)
  }

  func isAbove(_ rowId: String, _ shown: [String]) -> Bool {
    guard let index = order[rowId], let top = shown.compactMap({ order[$0] }).min() else {
      return false
    }
    return index < top
  }

  func noteShown(_ shown: [String]) {
    lastShownId = shown.first ?? lastShownId
  }

  func rowToReturnTo(rows: [String]) -> String? {
    lastShownId.flatMap { rows.contains($0) ? $0 : nil } ?? rows.first
  }
}

struct UnreadDivider: View {
  var body: some View {
    HStack(spacing: 8) {
      line
      Text(localized("New messages"))
        .textStyle(TextStyles.labelMedium)
        .foregroundStyle(SysColors.primary)
        .fixedSize()
      line
    }
    .padding(.vertical, 8)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier(A11yIdentifiers.room.unreadDivider)
  }

  private var line: some View {
    Rectangle()
      .fill(SysColors.primary.opacity(0.4))
      .frame(height: 1)
  }
}

struct UnreadPill: View {
  let title: String
  let isLoading: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if isLoading {
          ProgressView()
        } else {
          Image(systemName: "chevron.up")
        }
        Text(title)
          .textStyle(TextStyles.labelMedium)
      }
      .foregroundStyle(SysColors.primary)
      .padding(.horizontal, 14)
      .frame(minHeight: 36)
      .background(SysColors.onPrimary, in: Capsule())
      .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
      .frame(minHeight: 44)
    }
    .buttonStyle(.plain)
    .disabled(isLoading)
    .accessibilityLabel(title)
    .padding(.top, 4)
  }
}
