import DesignSystem
import Domain
import SwiftUI

struct JoinRequestsBanner: View {
  let viewModel: JoinRequestsViewModel
  let open: () -> Void

  var body: some View {
    if viewModel.showsBanner {
      Button(action: open) {
        HStack(spacing: 10) {
          Image(systemName: "person.crop.circle.badge.questionmark")
            .foregroundStyle(SysColors.primary)
          Text(viewModel.bannerTitle)
            .textStyle(TextStyles.labelMedium)
            .foregroundStyle(SysColors.onSurface)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.right")
            .font(.caption)
            .foregroundStyle(SysColors.textSecondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(SysColors.primary.opacity(0.08))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(viewModel.bannerTitle)
    }
  }
}

struct JoinRequestsScreen: View {
  @Bindable var viewModel: JoinRequestsViewModel

  var body: some View {
    List {
      if let message = viewModel.errorMessage {
        Text(message).foregroundStyle(SysColors.error)
      }
      ForEach(viewModel.requests) { request in
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 12) {
            TwakeAvatar(
              name: request.name, size: 40, pictureID: request.avatar?.source,
              load: request.avatar.map { reference in
                { @Sendable [viewModel] in await viewModel.picture(reference) }
              })
            VStack(alignment: .leading, spacing: 2) {
              Text(request.name).textStyle(TextStyles.titleSmall)
              if let reason = request.reason {
                Text(reason)
                  .textStyle(TextStyles.bodySmall)
                  .foregroundStyle(SysColors.textSecondary)
              }
            }
          }
          HStack {
            Button(localized("Accept")) { Task { await viewModel.accept(request) } }
              .accessibilityLabel(localized("Accept \(request.name)"))
            Button(localized("Decline")) { Task { await viewModel.decline(request) } }
              .accessibilityLabel(localized("Decline \(request.name)"))
            Button(localized("Decline and ban"), role: .destructive) {
              viewModel.prepareDeclineAndBan(request)
            }
            .accessibilityLabel(localized("Decline and ban \(request.name)"))
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        .padding(.vertical, 4)
      }
    }
    .navigationTitle(localized("Requests to join"))
    .navigationBarTitleDisplayMode(.inline)
    .task { await viewModel.markSeen() }
    .confirmationDialog(
      localized("Decline and ban?"),
      isPresented: Binding(
        get: { viewModel.pendingBan != nil },
        set: { if !$0 { viewModel.cancelDeclineAndBan() } }),
      titleVisibility: .visible
    ) {
      Button(localized("Decline and ban"), role: .destructive) {
        Task { await viewModel.confirmDeclineAndBan() }
      }
      Button(localized("Cancel"), role: .cancel) {}
    } message: {
      Text(localized("They will not be able to ask again."))
    }
  }
}
