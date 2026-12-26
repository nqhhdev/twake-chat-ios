import DesignSystem
import Domain
import SwiftUI

@MainActor
@Observable
public final class HelpViewModel {
  public private(set) var helpURL: URL?
  public private(set) var supportContact: String?
  public private(set) var errorMessage: String?
  public let report: ReportProblemViewModel?

  @ObservationIgnored private let capabilities: any ServerCapabilitiesRepository
  @ObservationIgnored private let openDirectChat: (@MainActor (String) async -> Bool)?

  public init(
    capabilities: any ServerCapabilitiesRepository,
    openDirectChat: (@MainActor (String) async -> Bool)?,
    reporter: (any ProblemReporting)? = nil
  ) {
    report = reporter.map(ReportProblemViewModel.init(reporter:))
    self.capabilities = capabilities
    self.openDirectChat = openDirectChat
  }

  public var hasRows: Bool { helpURL != nil || supportContact != nil || report != nil }

  public func load() async {
    let current = await capabilities.current()
    helpURL = current.build.supportURL
    supportContact = openDirectChat == nil ? nil : current.supportContact
    await report?.load()
  }

  public func chatWithSupport() async {
    errorMessage = nil
    guard let supportContact, let openDirectChat else { return }
    if await !openDirectChat(supportContact) {
      errorMessage = localized("Could not open the chat with support.")
    }
  }
}

struct HelpSection: View {
  let viewModel: HelpViewModel
  @State private var isReporting = false

  var body: some View {
    if viewModel.hasRows {
      Section {
        if let url = viewModel.helpURL {
          Link(destination: url) {
            SettingsRow(title: localized("Help"), icon: "questionmark.circle", detail: nil)
          }
          .accessibilityIdentifier("settings.help")
        }
        if viewModel.supportContact != nil {
          Button {
            Task { await viewModel.chatWithSupport() }
          } label: {
            SettingsRow(
              title: localized("Chat with Support"), icon: "bubble.left.and.text.bubble.right",
              detail: nil)
          }
          .accessibilityIdentifier("settings.supportChat")
        }
        if let report = viewModel.report {
          Button {
            isReporting = true
          } label: {
            SettingsRow(
              title: localized("Report a problem"), icon: "exclamationmark.bubble", detail: nil,
              lineLimit: nil)
          }
          .accessibilityIdentifier("settings.reportProblem")
          .sheet(isPresented: $isReporting) { ReportProblemScreen(viewModel: report) }
        }
        if let message = viewModel.errorMessage {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
    }
    if let report = viewModel.report {
      RecordLogsSection(viewModel: report)
    }
  }
}

private struct RecordLogsSection: View {
  let viewModel: ReportProblemViewModel

  var body: some View {
    Section {
      Toggle(
        localized("Record logs"),
        isOn: Binding(
          get: { viewModel.recording.isOn },
          set: { isOn in Task { await viewModel.setRecording(isOn) } })
      )
      .accessibilityIdentifier("settings.recordLogs")
    } footer: {
      VStack(alignment: .leading) {
        Text(
          localized(
            "Turn this on, repeat the problem, then report it. The files stay on this device and can hold names and ids. Recording ends after 24 hours, and the files are deleted the next time the app or a notification runs."
          ))
        if viewModel.recording.needsRelaunch {
          Text(localized("Close Twake Chat and open it again to start recording."))
        }
      }
    }
  }
}
