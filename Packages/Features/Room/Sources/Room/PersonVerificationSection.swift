import DesignSystem
import Domain
import Observation
import SwiftUI

struct PersonVerificationSection: View {
  let userId: String
  let verification: any PersonVerification
  @State private var model = PersonTrustModel()
  @State private var attempt = 0

  var body: some View {
    Section {
      switch model.trust {
      case nil:
        LabeledContent(localized("Verification")) { ProgressView() }
      case .unknown:
        Text(localized("Could not read this person’s verification."))
          .foregroundStyle(SysColors.textSecondary)
        Button(localized("Try again"), systemImage: "arrow.clockwise") {
          model.retry()
          attempt += 1
        }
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
      if model.trust == .notVerified {
        if verification.state == .verified {
          Text(
            localized("Verifying opens an encrypted direct chat with them if there is none yet."))
        } else if verification.state == .unverified {
          Text(localized("Verify this device before you verify other people."))
        }
      }
    }
    .task(id: [userId, String(attempt)]) {
      await verification.refreshState()
      while !Task.isCancelled, await model.read(userId, from: verification) {
        try? await Task.sleep(for: .seconds(3))
      }
    }
  }
}

@MainActor @Observable
final class PersonTrustModel {
  private(set) var trust: PersonTrust?

  func read(_ userId: String, from verification: any PersonVerification) async -> Bool {
    let found = await verification.trust(of: userId)
    if found != .unknown || trust == nil { trust = found }
    return trust != .unknown && trust != .noKeys
  }

  func retry() {
    trust = nil
  }
}
