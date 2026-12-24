import DesignSystem
import Domain
import SwiftUI

struct SendFailureHost: ViewModifier {
  let message: TimelineMessage
  let viewModel: RoomViewModel
  let isPreview: Bool

  func body(content: Content) -> some View {
    content.background {
      if let failure = message.explainedFailure, !isPreview {
        Color.clear
          .accessibilityHidden(true)
          .task(id: failure) { _ = await viewModel.roomMembers() }
          .sheet(isPresented: isPresented, onDismiss: viewModel.sendFailureDismissed) {
            SendFailureSheet(message: message, failure: failure, viewModel: viewModel)
          }
      }
    }
  }

  private var isPresented: Binding<Bool> {
    Binding {
      viewModel.isShowingSendFailure(of: message)
    } set: { shows in
      if !shows { viewModel.closeSendFailure() }
    }
  }
}

struct SendFailureButton: View {
  let message: TimelineMessage
  let failure: SendFailure
  let viewModel: RoomViewModel

  var body: some View {
    Button {
      viewModel.showSendFailure(message)
    } label: {
      Label(localized("Not sent, tap to see why"), systemImage: "exclamationmark.circle")
        .foregroundStyle(SysColors.error)
    }
    .buttonStyle(.plain)
    .accessibilityHint(viewModel.sendFailureReason(failure))
  }
}

struct SendFailureSheet: View {
  let message: TimelineMessage
  let failure: SendFailure
  let viewModel: RoomViewModel
  @State private var confirming: SendResolution?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Text(viewModel.sendFailureReason(failure))
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
        Text(explanation)
        ForEach(affected, id: \.self) { line in
          Text(line).font(.footnote).foregroundStyle(SysColors.textSecondary)
        }
        if let error = viewModel.sendFailureError {
          Text(error).foregroundStyle(SysColors.error)
        }
        actions
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(20)
    }
    .presentationDetents([.medium, .large])
    .alert(
      confirmationTitle, isPresented: isConfirming, presenting: confirming
    ) { resolution in
      Button(title(of: resolution), role: .destructive) {
        Task { await viewModel.resolveSendFailure(resolution, of: message) }
      }
      Button(localized("Cancel"), role: .cancel) {}
    } message: { resolution in
      Text(warning(of: resolution) + "\n\n" + affected.joined(separator: "\n"))
    }
  }

  @ViewBuilder private var actions: some View {
    VStack(spacing: 8) {
      if let resolution = RoomViewModel.resolution(for: failure) {
        action(title(of: resolution), icon: "paperplane") { confirming = resolution }
      }
      if failure == .verifyThisDevice, viewModel.onFixSession != nil {
        action(localized("Verify this device"), icon: "checkmark.shield") {
          viewModel.verifyAfterSendFailure()
        }
      }
      if offersSendAgain {
        action(localized("Send again"), icon: "arrow.clockwise") {
          Task { await viewModel.sendAgain(message) }
        }
      }
      action(localized("Delete"), icon: "trash", role: .destructive) {
        Task { await viewModel.deleteUnsent(message) }
      }
    }
    .padding(.top, 8)
  }

  private func action(
    _ title: String, icon: String, role: ButtonRole? = nil, perform: @escaping () -> Void
  ) -> some View {
    Button(role: role, action: perform) {
      Label(title, systemImage: icon)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 32)
    }
    .buttonStyle(.bordered)
  }

  private var offersSendAgain: Bool {
    switch failure {
    case .network, .verifyThisDevice, .sessionExpired, .server: true
    case .identityChanged, .insecureDevices, .invalidMedia: false
    }
  }

  private var explanation: String {
    switch failure {
    case .network:
      localized("The message is sent when the connection is back.")
    case .identityChanged:
      localized(
        "You verified these people before, but their identity has changed. Check with them in another way before you send."
      )
    case .insecureDevices:
      localized(
        "These devices are not verified by their owner, so they may not be safe. Check with their owner before you send."
      )
    case .verifyThisDevice:
      localized("Verify this device, then send the message again.")
    case .sessionExpired:
      localized("Send the message again once you are signed in and connected.")
    case .invalidMedia:
      localized("Delete this message and attach the file again.")
    case .server(let detail):
      detail.isEmpty ? localized("Try to send the message again, or delete it.") : detail
    }
  }

  private var affected: [String] {
    switch failure {
    case .identityChanged(let userIds):
      userIds.map(identified)
    case .insecureDevices(let devices):
      devices.keys.sorted().map { userId in
        identified(userId) + ": " + (devices[userId] ?? []).sorted().joined(separator: ", ")
      }
    case .network, .verifyThisDevice, .sessionExpired, .invalidMedia, .server:
      []
    }
  }

  private func identified(_ userId: String) -> String {
    let name = viewModel.memberName(userId)
    return name == userId ? userId : "\(name) (\(userId))"
  }

  private var isConfirming: Binding<Bool> {
    Binding {
      confirming != nil
    } set: { shows in
      if !shows { confirming = nil }
    }
  }

  private var confirmationTitle: String {
    switch confirming {
    case .trustDevices: localized("Send to unverified devices?")
    case .withdrawVerification, nil: localized("Send without verification?")
    }
  }

  private func title(of resolution: SendResolution) -> String {
    switch resolution {
    case .withdrawVerification: localized("Resend anyway (withdraw verification)")
    case .trustDevices: localized("Send to unverified devices")
    }
  }

  private func warning(of resolution: SendResolution) -> String {
    switch resolution {
    case .withdrawVerification:
      localized(
        "You will stop treating these people as verified, and they will be able to read this message. Someone else could be using their account."
      )
    case .trustDevices:
      localized(
        "These devices will be able to read this message and the next ones you send from this device, even though they are not verified."
      )
    }
  }
}
