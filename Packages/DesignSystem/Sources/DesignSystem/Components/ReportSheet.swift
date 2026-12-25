import SwiftUI

public struct ReportSheet: View {
  @Bindable private var flow: ReportFlow
  @Environment(\.dismiss) private var dismiss

  public init(flow: ReportFlow) {
    self.flow = flow
  }

  private var closeTitle: String {
    if flow.isDone { return localized("Done") }
    return flow.isSent ? localized("Close") : localized("Cancel")
  }

  public var body: some View {
    NavigationStack {
      Form {
        if flow.isDone {
          Label(localized("Report sent"), systemImage: "checkmark.circle")
        } else {
          Section {
            if !flow.isSent || !flow.reason.isEmpty {
              TextField(localized("Reason (optional)"), text: $flow.reason, axis: .vertical)
                .lineLimit(3...8)
                .disabled(flow.isSent || flow.isWorking)
            }
          } footer: {
            Text(localized("The administrators of your server receive the report."))
          }
          if !flow.choices.isEmpty {
            Section {
              ForEach($flow.choices) { $choice in
                Toggle(choice.label, isOn: $choice.isOn)
              }
            }
            .disabled(flow.isSent || flow.isWorking)
          }
          if !flow.shownLeaveNotes.isEmpty {
            Section {
              Text(flow.shownLeaveNotes.joined(separator: "\n"))
                .foregroundStyle(SysColors.textSecondary)
            }
          }
          Section {
            if let message = flow.errorMessage {
              Text(message).foregroundStyle(SysColors.error)
            }
            Button(flow.actionTitle, role: .destructive) { Task { await flow.submit() } }
              .disabled(flow.isWorking || flow.isUnsupported)
            if let title = flow.giveUpTitle {
              Button(title) {
                Task {
                  await flow.giveUp()
                  dismiss()
                }
              }
              .disabled(flow.isWorking)
            }
            if flow.isWorking {
              ProgressView().frame(maxWidth: .infinity)
            }
          }
        }
      }
      .navigationTitle(flow.title)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(closeTitle) { dismiss() }
            .disabled(flow.isWorking)
        }
      }
    }
    .interactiveDismissDisabled(flow.isWorking)
    .onChange(of: flow.errorMessage) { _, message in
      if let message { AccessibilityNotification.Announcement(message).post() }
    }
    .onChange(of: flow.isDone) { _, isDone in
      if isDone, !flow.leftChat {
        AccessibilityNotification.Announcement(localized("Report sent")).post()
      }
    }
  }
}
