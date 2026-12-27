import DesignSystem
import SwiftUI

final class VisibleRows {
  private var gone: Set<String> = []
  var frames: [String: CGRect] = [:]
  var viewport = CGRect.zero
  private var lastShownId: String?

  func appeared(_ rowId: String) {
    gone.remove(rowId)
  }

  func disappeared(_ rowId: String) {
    gone.insert(rowId)
  }

  func isLaidOut(_ rowId: String) -> Bool { !gone.contains(rowId) }

  func noteShown(_ messages: [String]) {
    lastShownId = onScreen(messages).first ?? lastShownId
  }

  func rowToReturnTo(messages: [String]) -> String? {
    lastShownId.flatMap { messages.contains($0) ? $0 : nil } ?? messages.first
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
