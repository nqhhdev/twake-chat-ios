import DesignSystem
import Domain
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SecurityScreen: View {
  let viewModel: SettingsViewModel
  @State private var key = ""
  @State private var isVerifying = false
  @State private var isConfirmingReset = false
  @State private var resetPassword = ""

  var body: some View {
    List {
      if let verification = viewModel.verification {
        Section {
          HStack {
            Text(localized("This device"))
            Spacer()
            HStack(spacing: 6) {
              Image(
                systemName: verification.state == .verified
                  ? "checkmark.seal.fill" : "exclamationmark.shield")
              Text(
                verification.state == .verified ? localized("Verified") : localized("Not verified"))
            }
            .foregroundStyle(verification.state == .verified ? SysColors.success : SysColors.error)
          }
          .accessibilityElement(children: .combine)
          if verification.state != .verified {
            Button(localized("Verify with another device")) {
              isVerifying = true
              Task { await verification.start() }
            }
          }
        } footer: {
          Text(
            localized(
              "A verified device is trusted by your other devices and can read your older encrypted messages."
            )
          )
        }
      }
      if let appLock = viewModel.appLock {
        AppLockSection(lock: appLock)
      }
      if let widgets = viewModel.widgets {
        WidgetPreviewSection(widgets: widgets, isLocked: viewModel.appLock?.isEnabled == true)
      }
      if viewModel.activitySharing != nil {
        ActivitySharingSection(viewModel: viewModel)
      }
      if viewModel.mediaPreviewConfig != nil {
        MediaPreviewSection(viewModel: viewModel)
      }
      Section {
        if let devices = viewModel.devices {
          NavigationLink {
            DevicesScreen(viewModel: devices)
          } label: {
            Label(localized("Devices"), systemImage: "laptopcomputer.and.iphone")
          }
        }
        NavigationLink {
          BlockedUsersScreen(viewModel: viewModel)
        } label: {
          Label(localized("Blocked people"), systemImage: "hand.raised")
        }
      }
      Section {
        LabeledContent(localized("Chat backup"), value: statusText)
      } footer: {
        Text(
          localized(
            "Your messages are encrypted. The recovery key unlocks older messages on a new device.")
        )
      }
      switch viewModel.recoveryStatus {
      case .incomplete:
        Section(localized("Enter recovery key")) {
          SecureField(localized("Recovery key"), text: $key)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Button(localized("Unlock old messages")) { Task { await viewModel.recover(with: key) } }
            .disabled(key.isEmpty || viewModel.isWorking)
        }
      case .disabled:
        Section {
          Button(localized("Set up chat backup")) { Task { await viewModel.enableRecovery() } }
            .disabled(viewModel.isWorking)
        }
      case .enabled, .unknown:
        EmptyView()
      }
      if viewModel.didRecover {
        Section {
          Label(localized("Old messages are unlocked."), systemImage: "checkmark.seal")
            .foregroundStyle(
              SysColors.success)
        }
        .transition(.scale.combined(with: .opacity))
      }
      if viewModel.didResetIdentity {
        Section {
          Label(
            localized("Your identity was reset. Set up the chat backup again."),
            systemImage: "checkmark.shield"
          )
          .foregroundStyle(SysColors.success)
        }
        .transition(.scale.combined(with: .opacity))
      }
      if let message = viewModel.errorMessage {
        Section { Text(message).foregroundStyle(SysColors.error) }
      }
      if viewModel.isWorking {
        Section { ProgressView().frame(maxWidth: .infinity) }
      }
      Section {
        Button(localized("Reset identity"), role: .destructive) { isConfirmingReset = true }
          .disabled(viewModel.isWorking)
      } footer: {
        Text(
          localized(
            "Only if you lost every device and your recovery key. Your verified devices and people must verify you again, and older encrypted messages stay locked."
          )
        )
      }
    }
    .task { await viewModel.followMediaPreviews() }
    .task { await viewModel.loadActivitySharing() }
    .twakeTitle(localized("Privacy & Security"))
    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: viewModel.didResetIdentity)
    .confirmationDialog(
      localized("Reset your identity?"), isPresented: $isConfirmingReset, titleVisibility: .visible
    ) {
      Button(localized("Reset"), role: .destructive) {
        Task { await viewModel.startIdentityReset() }
      }
    } message: {
      Text(localized("This cannot be undone."))
    }
    .alert(
      localized("Confirm with your password"),
      isPresented: Binding(
        get: { viewModel.identityReset == .password },
        set: { if !$0 { resetPassword = "" } })
    ) {
      SecureField(localized("Password"), text: $resetPassword)
      Button(localized("Cancel"), role: .cancel) { Task { await viewModel.cancelIdentityReset() } }
      Button(localized("Reset"), role: .destructive) {
        let typed = resetPassword
        resetPassword = ""
        Task { await viewModel.finishIdentityReset(password: typed) }
      }
    }
    .sheet(
      isPresented: Binding(
        get: { if case .webApproval = viewModel.identityReset { true } else { false } },
        set: { if !$0 { Task { await viewModel.finishIdentityReset() } } })
    ) {
      if case .webApproval(let url) = viewModel.identityReset {
        SafariView(url: url).ignoresSafeArea()
      }
    }
    .task { await viewModel.verification?.refreshState() }
    .sheet(isPresented: $isVerifying) {
      if let verification = viewModel.verification {
        VerificationSheet(viewModel: verification)
      }
    }
    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: viewModel.didRecover)
    .sheet(
      isPresented: Binding(
        get: { viewModel.newRecoveryKey != nil },
        set: { if !$0 { viewModel.dismissNewRecoveryKey() } })
    ) {
      if let key = viewModel.newRecoveryKey {
        RecoveryKeySheet(key: key) { viewModel.dismissNewRecoveryKey() }
      }
    }
  }

  private var statusText: String {
    switch viewModel.recoveryStatus {
    case .enabled: localized("On")
    case .disabled: localized("Off")
    case .incomplete: localized("Needs your recovery key")
    case .unknown: localized("Checking…")
    }
  }
}

public struct RecoveryKeySheet: View {
  let key: String
  let done: () -> Void
  @State private var isCaptured = false
  @State private var didCopy = false

  public init(key: String, done: @escaping () -> Void) {
    self.key = key
    self.done = done
  }

  public var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "key.horizontal").font(.system(size: 40)).foregroundStyle(SysColors.primary)
      Text(localized("Recovery key")).textStyle(TextStyles.titleLarge)
      Text(
        localized(
          "Store securely on this device or in your password manager. You need it to read old messages on a new device."
        )
      )
      .textStyle(TextStyles.bodyMedium)
      .foregroundStyle(SysColors.textSecondary)
      .multilineTextAlignment(.center)
      Text(key)
        .font(.system(.body, design: .monospaced))
        .blur(radius: isCaptured ? 12 : 0)
        .accessibilityHidden(isCaptured)
        .overlay {
          if isCaptured {
            Text(localized("Hidden while the screen is recorded"))
              .font(.footnote)
              .multilineTextAlignment(.center)
              .padding(.horizontal, 8)
          }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(SysColors.surface, in: .rect(cornerRadius: 12))
      HStack {
        Button(localized("Copy"), systemImage: "doc.on.doc") {
          let paste = SecretPasteboard.paste(for: key, now: .now)
          UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: paste.text]],
            options: [.localOnly: paste.localOnly, .expirationDate: paste.expirationDate])
          didCopy = true
          AccessibilityNotification.Announcement(
            localized("Copied. It is removed from the clipboard in 1 minute.")
          ).post()
        }
        ShareLink(item: key)
      }
      .buttonStyle(.bordered)
      Button(localized("Done"), action: done).buttonStyle(.twakePrimary)
    }
    .overlay(alignment: .top) {
      if didCopy {
        Text(localized("Copied. It is removed from the clipboard in 1 minute."))
          .font(.footnote)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.thinMaterial, in: .capsule)
          .padding(.top, 8)
      }
    }
    .background { SceneCaptureReader(isCaptured: $isCaptured).frame(width: 0, height: 0) }
    .padding(24)
    .presentationDetents([.medium, .large])
    .interactiveDismissDisabled()
  }
}

private struct WidgetPreviewSection: View {
  let widgets: any WidgetSettings
  let isLocked: Bool

  var body: some View {
    Section {
      Toggle(
        localized("Message previews in widgets"),
        isOn: Binding(
          get: { widgets.showsPreviews && !isLocked },
          set: { widgets.setShowsPreviews($0) })
      )
      .disabled(isLocked)
    } footer: {
      Text(
        localized(
          "Widgets can show the last message of your chats on the Home Screen. With App Lock on, they show only the number of unread messages."
        ))
    }
  }
}

private struct ActivitySharingSection: View {
  let viewModel: SettingsViewModel

  var body: some View {
    Section {
      if let shares = viewModel.sharesActivity {
        Toggle(
          localized("Share read receipts and typing"),
          isOn: Binding(
            get: { shares },
            set: { new in Task { await viewModel.setSharesActivity(new) } }))
      } else {
        LabeledContent(localized("Share read receipts and typing")) {
          if viewModel.isLoadingActivitySharing {
            ProgressView()
          } else {
            Text(localized("Unavailable"))
          }
        }
      }
      if let message = viewModel.activitySharingError {
        Text(message).foregroundStyle(SysColors.error)
      }
    } footer: {
      Text(
        localized(
          "When off, others do not see what you have read or that you are typing. You still see their read receipts and typing."
        ))
    }
  }
}

private struct MediaPreviewSection: View {
  let viewModel: SettingsViewModel

  var body: some View {
    Section {
      Picker(
        localized("Show media in the timeline"),
        selection: Binding(
          get: { viewModel.mediaPreviewConfig?.previews ?? .always },
          set: { new in Task { await viewModel.setMediaPreviews(new) } })
      ) {
        Text(localized("Always")).tag(MediaPreviews.always)
        Text(localized("In private chats only")).tag(MediaPreviews.privateChats)
        Text(localized("Never")).tag(MediaPreviews.never)
      }
      .pickerStyle(.navigationLink)
      Toggle(
        localized("Show avatars in invitations"),
        isOn: Binding(
          get: { viewModel.mediaPreviewConfig?.showsInviteAvatars ?? true },
          set: { new in Task { await viewModel.setShowsInviteAvatars(new) } }))
      if let message = viewModel.mediaPreviewError {
        Text(message).foregroundStyle(SysColors.error)
      }
    } header: {
      Text(localized("Media"))
    } footer: {
      Text(
        localized(
          "Hidden pictures, videos and stickers load only when you tap Show. Link preview pictures and custom emotes in messages stay hidden, without Show. The sticker picker and emote suggestions that you open still load them. These settings follow your account, but only apps that support them apply them."
        ))
    }
  }
}
