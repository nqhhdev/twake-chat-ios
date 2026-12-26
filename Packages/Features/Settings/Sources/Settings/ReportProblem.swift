import DesignSystem
import Domain
import SwiftUI
import UIKit

public enum ProblemReportDefaults {
  public static let shakeKey = "shakeToReportProblem"
}

public struct ProblemReportArchive: Identifiable, Equatable {
  public let url: URL

  public var id: URL { url }
}

@MainActor
@Observable
public final class ReportProblemViewModel: Identifiable {
  public var text = ""
  public var includesLogs = true
  public var archive: ProblemReportArchive?
  public private(set) var files: [ProblemLogFile] = []
  public private(set) var isPreparing = false
  public private(set) var errorMessage: String?
  public private(set) var recording = LogRecordingState()

  @ObservationIgnored private let reporter: any ProblemReporting
  @ObservationIgnored private var making: Task<URL, any Error>?

  public init(reporter: any ProblemReporting) {
    self.reporter = reporter
  }

  public func load() async {
    recording = await reporter.recordingState()
    files = await reporter.logFiles()
  }

  public func setRecording(_ isOn: Bool) async {
    recording = await reporter.setRecording(isOn)
    files = await reporter.logFiles()
  }

  public func share() async {
    guard !isPreparing else { return }
    isPreparing = true
    defer { isPreparing = false }
    errorMessage = nil
    let description = text
    let includeLogs = includesLogs && !files.isEmpty
    let work = Task { [reporter] in
      try await reporter.makeReport(description: description, includeLogs: includeLogs)
    }
    making = work
    let result = await work.result
    making = nil
    guard !work.isCancelled else { return await reporter.discardReport() }
    switch result {
    case .success(let url): archive = ProblemReportArchive(url: url)
    case .failure: errorMessage = localized("Could not prepare the report.")
    }
  }

  public func discard() async {
    making?.cancel()
    archive = nil
    await reporter.discardReport()
  }
}

public struct ReportProblemScreen: View {
  @Bindable private var viewModel: ReportProblemViewModel
  @AppStorage(ProblemReportDefaults.shakeKey) private var opensOnShake = false
  @Environment(\.dismiss) private var dismiss

  public init(viewModel: ReportProblemViewModel) {
    self.viewModel = viewModel
  }

  public var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(localized("What went wrong?"), text: $viewModel.text, axis: .vertical)
            .lineLimit(4...10)
            .accessibilityIdentifier("reportProblem.description")
        }
        Section {
          if !viewModel.files.isEmpty {
            Toggle(localized("Include logs"), isOn: $viewModel.includesLogs)
              .accessibilityIdentifier("reportProblem.includeLogs")
            if viewModel.includesLogs {
              ForEach(viewModel.files) { file in
                LabeledContent(
                  file.name, value: Int64(file.size).formatted(.byteCount(style: .file))
                )
                .accessibilityElement(children: .combine)
              }
            }
          } else if !viewModel.recording.isOn {
            Text(localized("No logs yet. Turn on recording, repeat the problem, then report it."))
            Button(localized("Record logs")) {
              Task { await viewModel.setRecording(true) }
            }
            .accessibilityIdentifier("reportProblem.recordLogs")
          }
          if viewModel.recording.needsRelaunch {
            Text(localized("Close Twake Chat and open it again to start recording."))
          }
        } footer: {
          if !viewModel.files.isEmpty {
            Text(
              localized(
                "Most names, all message text we recognise and keys are removed. User and room ids stay. Look at the file before you share it."
              ))
          }
        }
        Section {
          Button {
            Task { await viewModel.share() }
          } label: {
            HStack {
              Text(localized("Share report"))
              if viewModel.isPreparing {
                Spacer()
                ProgressView()
              }
            }
          }
          .disabled(viewModel.isPreparing)
          .accessibilityIdentifier("reportProblem.share")
          if let message = viewModel.errorMessage {
            Text(message).foregroundStyle(SysColors.error)
          }
        } footer: {
          Text(
            localized(
              "Your description and the app, iOS and device model versions are included. You choose where to send the report."
            ))
        }
        Section {
          Toggle(localized("Shake to report a problem"), isOn: $opensOnShake)
        }
      }
      .navigationTitle(localized("Report a problem"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
      }
      .task { await viewModel.load() }
      .sheet(item: $viewModel.archive, onDismiss: { Task { await viewModel.discard() } }) {
        ActivitySheet(url: $0.url) { viewModel.archive = nil }
      }
    }
    .onDisappear { Task { await viewModel.discard() } }
  }
}

private struct ActivitySheet: UIViewControllerRepresentable {
  let url: URL
  let finished: @MainActor () -> Void

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    controller.completionWithItemsHandler = { _, _, _, _ in
      MainActor.assumeIsolated { finished() }
    }
    return controller
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
