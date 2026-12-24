import DesignSystem
import Domain
import SwiftUI

struct PersonVerificationSection: View {
  let userId: String
  let verification: any PersonVerification
  @State private var trust: PersonTrust = .unknown

  var body: some View {
    Section {
      switch trust {
      case .unknown:
        LabeledContent(localized("Verification")) { ProgressView() }
      case .verified:
        Label(localized("Verified"), systemImage: "checkmark.seal.fill")
          .foregroundStyle(SysColors.success)
      case .notVerified:
        Label(localized("Not verified"), systemImage: "shield")
        if verification.state == .verified {
          Button(localized("Verify"), systemImage: "checkmark.shield") {
            Task { await verification.verify(userId: userId) }
          }
        }
      case .noKeys:
        Text(localized("This person has no encryption identity, so they can’t be verified."))
          .foregroundStyle(SysColors.textSecondary)
      }
    } footer: {
      if trust == .notVerified, verification.state == .unverified {
        Text(localized("Verify this device before you verify other people."))
      }
    }
    .task(id: userId) {
      await verification.refreshState()
      while !Task.isCancelled {
        let found = await verification.trust(of: userId)
        if found != .unknown || trust == .unknown { trust = found }
        if found == .noKeys { return }
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }
}
