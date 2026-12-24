import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct SpaceAccessViewModelTests {
  private let offer = SpaceAccessOffer(
    spaceId: "!space", spaceName: "Team", isSpacePublic: true, isEncrypted: true,
    sharesEarlierMessages: true)

  private func details(canChangeAccess: Bool) -> RoomDetails {
    RoomDetails(
      id: "!room", name: "Design", topic: nil, alias: nil, isDirect: false, isEncrypted: true,
      isPublic: false, joinedMemberCount: 2, joinRule: .invite, canChangeAccess: canChangeAccess)
  }

  private func model(_ repository: FakeRoomDetailsRepository) -> SpaceAccessViewModel {
    SpaceAccessViewModel(repository: repository, roomId: "!room") {}
  }

  @Test func theRowNeedsThePowerToChangeWhoCanJoin() async {
    let repository = FakeRoomDetailsRepository()
    repository.spaceOffers = [offer]
    let viewModel = model(repository)
    await viewModel.load(for: details(canChangeAccess: false))
    #expect(viewModel.offers.isEmpty)
    await viewModel.load(for: details(canChangeAccess: true))
    #expect(viewModel.offers == [offer])
  }

  @Test func allowingAsksForThatSpaceAndTheRowGoes() async {
    let repository = FakeRoomDetailsRepository()
    repository.spaceOffers = [offer]
    let viewModel = model(repository)
    await viewModel.load(for: details(canChangeAccess: true))
    await viewModel.allow(offer)
    #expect(repository.allowedSpaces == ["!space"])
    #expect(viewModel.offers.isEmpty)
    #expect(viewModel.errorMessage == nil)
  }

  @Test func theConfirmationSaysWhoGetsAccessAndWhatTheyCanRead() {
    let text = model(FakeRoomDetailsRepository()).explanation(of: offer)
    #expect(text.contains("Members of Team can join"))
    #expect(text.contains("Anyone can become a member of Team."))
    #expect(text.contains("may not be able to decrypt"))
  }

  @Test func aRoomOpenToSpacesCanGoBackToInviteOnly() async {
    let repository = FakeRoomDetailsRepository()
    repository.isOpenToSpaces = true
    let viewModel = model(repository)
    await viewModel.load(for: details(canChangeAccess: false))
    #expect(!viewModel.isOpenToSpaces)
    await viewModel.load(for: details(canChangeAccess: true))
    #expect(viewModel.isOpenToSpaces)
    repository.isOpenToSpaces = false
    await viewModel.inviteOnly()
    #expect(repository.changes == ["join rule invite"])
    #expect(!viewModel.isOpenToSpaces)
  }
}
