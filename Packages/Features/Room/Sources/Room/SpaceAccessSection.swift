import DesignSystem
import Domain
import Observation
import SwiftUI

@MainActor @Observable
public final class SpaceAccessViewModel {
  public private(set) var offers: [SpaceAccessOffer] = []
  public private(set) var isOpenToSpaces = false
  public private(set) var errorMessage: String?
  public private(set) var isChanging = false

  @ObservationIgnored private let repository: any RoomDetailsRepository
  @ObservationIgnored private let roomId: String
  @ObservationIgnored private let onChanged: @MainActor () async -> Void

  public init(
    repository: any RoomDetailsRepository, roomId: String,
    onChanged: @escaping @MainActor () async -> Void
  ) {
    self.repository = repository
    self.roomId = roomId
    self.onChanged = onChanged
  }

  public func load(for details: RoomDetails) async {
    guard details.canChangeAccess, !details.isDirect else {
      offers = []
      isOpenToSpaces = false
      return
    }
    await reload()
  }

  private func reload() async {
    let access = await repository.spaceAccess(roomId: roomId)
    offers = access.offers
    isOpenToSpaces = access.isOpenToSpaces
  }

  public func allow(_ offer: SpaceAccessOffer) async {
    guard !isChanging, offers.contains(offer) else { return }
    isChanging = true
    defer { isChanging = false }
    errorMessage = nil
    do {
      try await repository.letSpaceMembersJoin(spaceId: offer.spaceId, roomId: roomId)
    } catch RoomDetailsError.unsupportedRoomVersion {
      errorMessage = localized("This chat is too old to let space members join.")
      return
    } catch {
      errorMessage = localized("Could not change who can join. Please try again.")
      return
    }
    await reload()
    await onChanged()
  }

  public func inviteOnly() async {
    guard !isChanging, isOpenToSpaces else { return }
    isChanging = true
    defer { isChanging = false }
    errorMessage = nil
    do {
      try await repository.setJoinRule(.invite, roomId: roomId)
    } catch {
      errorMessage = localized("Could not change who can join. Please try again.")
      return
    }
    await reload()
    await onChanged()
  }

  public func explanation(of offer: SpaceAccessOffer) -> String {
    var lines = [
      localized("Members of \(offer.spaceName) can join this chat without an invitation.")
    ]
    if offer.isSpacePublic {
      lines.append(localized("Anyone can become a member of \(offer.spaceName)."))
    }
    if !offer.sharesEarlierMessages {
      lines.append(localized("New members cannot read messages sent before they joined."))
    } else if offer.isEncrypted {
      lines.append(
        localized(
          "New members get earlier messages but may not be able to decrypt them."))
    } else {
      lines.append(localized("New members can read earlier messages."))
    }
    return lines.joined(separator: " ")
  }
}

struct SpaceAccessSection: View {
  let viewModel: SpaceAccessViewModel
  @State private var confirming: SpaceAccessOffer?
  @State private var isConfirmingInviteOnly = false

  var body: some View {
    if !viewModel.offers.isEmpty || viewModel.isOpenToSpaces || viewModel.errorMessage != nil {
      Section {
        ForEach(viewModel.offers) { offer in
          row(offer)
        }
        if viewModel.isOpenToSpaces {
          inviteOnlyRow
        }
      } footer: {
        if let message = viewModel.errorMessage {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
    }
  }

  private var inviteOnlyRow: some View {
    Button(localized("Only invited people")) { isConfirmingInviteOnly = true }
      .disabled(viewModel.isChanging)
      .alert(localized("Only invited people"), isPresented: $isConfirmingInviteOnly) {
        Button(localized("Cancel"), role: .cancel) {}
        Button(localized("Change")) { Task { await viewModel.inviteOnly() } }
      } message: {
        Text(
          localized(
            "Only people you invite can join from now on. People already in this chat stay."))
      }
  }

  private func row(_ offer: SpaceAccessOffer) -> some View {
    Button(localized("Let members of \(offer.spaceName) join")) { confirming = offer }
      .disabled(viewModel.isChanging)
      .alert(
        localized("Let space members join?"),
        isPresented: Binding(
          get: { confirming == offer }, set: { if !$0 { confirming = nil } })
      ) {
        Button(localized("Cancel"), role: .cancel) {}
        Button(localized("Allow")) { Task { await viewModel.allow(offer) } }
      } message: {
        Text(viewModel.explanation(of: offer))
      }
  }
}
