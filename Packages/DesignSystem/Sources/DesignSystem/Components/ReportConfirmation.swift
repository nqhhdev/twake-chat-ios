import SwiftUI

@MainActor @Observable
public final class ReportConfirmation {
  public static let shared = ReportConfirmation()
  public private(set) var isPending = false

  public init() {}

  func post() {
    isPending = true
  }

  func clear() {
    isPending = false
  }
}

private struct ReportConfirmationBanner: ViewModifier {
  let confirmation: ReportConfirmation

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        if confirmation.isPending {
          Label(localized("Report sent"), systemImage: "checkmark.circle")
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 8)
        }
      }
      .task(id: confirmation.isPending) {
        guard confirmation.isPending else { return }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        AccessibilityNotification.Announcement(localized("Report sent")).post()
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled else { return }
        confirmation.clear()
      }
  }
}

extension View {
  @MainActor
  public func reportConfirmationBanner(_ confirmation: ReportConfirmation = .shared) -> some View {
    modifier(ReportConfirmationBanner(confirmation: confirmation))
  }
}
