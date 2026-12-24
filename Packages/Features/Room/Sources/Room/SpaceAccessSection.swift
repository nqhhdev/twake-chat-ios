import DesignSystem
import Domain
import Observation
import SwiftUI

@MainActor @Observable
public final class SpaceAccessViewModel {
  public private(set) var offers: [SpaceAccessOffer] = []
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
      return
    }
    await reload()
  }

  private func reload() async {
    offers = await repository.spaceAccessOffers(roomId: roomId)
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

  var body: some View {
    if !viewModel.offers.isEmpty || viewModel.errorMessage != nil {
      Section {
        ForEach(viewModel.offers) { offer in
          row(offer)
        }
      } footer: {
        if let message = viewModel.errorMessage {
          Text(message).foregroundStyle(SysColors.error)
        }
      }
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
