import DesignSystem
import Domain
import SwiftUI

struct RoomPublicationInputs: Equatable {
  let joinRule: RoomDetails.JoinRule?
  let alias: String?
  let isEncrypted: Bool
  let canChangeAccess: Bool

  init(_ details: RoomDetails) {
    joinRule = details.joinRule
    alias = details.alias
    isEncrypted = details.isEncrypted
    canChangeAccess = details.canChangeAccess
  }
}

struct RoomPublicationSection: View {
  @Bindable var viewModel: RoomPublicationViewModel
  let details: RoomDetails

  var body: some View {
    if viewModel.showsListing(for: details) || viewModel.showsAddress(for: details)
      || viewModel.errorMessage != nil || viewModel.loadFailed
    {
      Section {
        if let publication = viewModel.publication {
          if viewModel.showsListing(for: details) {
            listing(publication.listing)
          }
          if viewModel.showsAddress(for: details) {
            address(publication)
          }
        }
        if viewModel.loadFailed {
          Text(localized("Could not load the public directory settings."))
            .foregroundStyle(SysColors.error)
          Button(localized("Try again")) { Task { await viewModel.load() } }
        }
      } footer: {
        if let message = viewModel.errorMessage {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
      .disabled(viewModel.isChanging)
    }
  }

  @ViewBuilder private func listing(_ listing: RoomPublication.Listing) -> some View {
    if listing == .unknown {
      LabeledContent(localized("Listed in the public directory"), value: localized("Unknown"))
      Button(localized("Try again")) { Task { await viewModel.load() } }
    } else {
      Toggle(
        localized("Listed in the public directory"),
        isOn: Binding(
          get: { listing == .listed },
          set: { new in Task { await viewModel.setListed(new, for: details) } }))
    }
  }

  @ViewBuilder private func address(_ publication: RoomPublication) -> some View {
    if let address = publication.address {
      LabeledContent(localized("Address"), value: address)
    }
    VStack(alignment: .leading, spacing: 4) {
      Text(localized("Room address"))
      HStack(spacing: 2) {
        Text(verbatim: "#").foregroundStyle(SysColors.textSecondary)
        TextField(localized("address"), text: $viewModel.addressDraft)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityLabel(localized("Room address"))
        Text(verbatim: ":\(publication.serverName)")
          .foregroundStyle(SysColors.textSecondary)
          .lineLimit(1)
      }
    }
    Button(localized("Save address")) { Task { await viewModel.saveAddress() } }
      .disabled(!viewModel.canSaveAddress)
    if publication.address != nil {
      Button(localized("Remove address"), role: .destructive) {
        Task { await viewModel.removeAddress() }
      }
    }
  }
}
