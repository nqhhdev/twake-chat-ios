import Domain
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct RoomPublicationViewModelTests {
  private func details(
    isEncrypted: Bool = false, joinRule: RoomDetails.JoinRule = .public
  ) -> RoomDetails {
    RoomDetails(
      id: "!room", name: "Design", topic: nil, alias: nil, isDirect: false,
      isEncrypted: isEncrypted, isPublic: true, joinedMemberCount: 2, joinRule: joinRule,
      canChangeAccess: true)
  }

  private func repository(
    listing: RoomPublication.Listing = .unlisted, address: String? = nil
  ) -> FakeRoomDetailsRepository {
    let repository = FakeRoomDetailsRepository()
    repository.currentPublication = RoomPublication(
      listing: listing, address: address, serverName: "example.org")
    return repository
  }

  private func model(_ repository: FakeRoomDetailsRepository) async -> RoomPublicationViewModel {
    let viewModel = RoomPublicationViewModel(repository: repository, roomId: "!room") {}
    await viewModel.load()
    return viewModel
  }

  @Test func nothingShowsWhenTheServerDoesNotOfferIt() async {
    let viewModel = await model(FakeRoomDetailsRepository())
    #expect(!viewModel.showsListing(for: details()))
    #expect(!viewModel.showsAddress(for: details()))
  }

  @Test func theSwitchShowsTheDirectoryAndWritesIt() async {
    let repository = repository()
    let viewModel = await model(repository)

    await viewModel.setListed(true, for: details())

    #expect(repository.changes == ["listed true"])
    #expect(viewModel.publication?.listing == .listed)
    #expect(repository.publicationReads == 2)
  }

  @Test func aRefusedWritePutsTheSwitchBackAndSaysWhy() async {
    let repository = repository()
    repository.changeResult = .failure(.requestFailed)
    let viewModel = await model(repository)

    await viewModel.setListed(true, for: details())

    #expect(viewModel.publication?.listing == .unlisted)
    #expect(viewModel.errorMessage != nil)
  }

  @Test func anUnknownStateIsNotShownAsUnlistedAndIsNotWritten() async {
    let repository = repository(listing: .unknown)
    let viewModel = await model(repository)

    await viewModel.setListed(true, for: details())

    #expect(viewModel.publication?.listing == .unknown)
    #expect(repository.changes.isEmpty)
  }

  @Test func anEncryptedRoomCannotBeListed() async {
    let repository = repository()
    let viewModel = await model(repository)
    let encrypted = details(isEncrypted: true, joinRule: .knock)

    #expect(!viewModel.showsListing(for: encrypted))
    #expect(!viewModel.showsAddress(for: encrypted))
    await viewModel.setListed(true, for: encrypted)
    #expect(repository.changes.isEmpty)
  }

  @Test func anEncryptedRoomListedElsewhereCanOnlyBeUnlisted() async {
    let repository = repository(listing: .listed)
    let viewModel = await model(repository)
    let encrypted = details(isEncrypted: true)

    #expect(viewModel.showsListing(for: encrypted))
    await viewModel.setListed(false, for: encrypted)
    #expect(repository.changes == ["listed false"])
  }

  @Test func anInvalidAddressIsRefusedBeforeAnyCall() async {
    let repository = repository()
    let viewModel = await model(repository)
    viewModel.addressDraft = "My Team"

    await viewModel.saveAddress()

    #expect(repository.changes.isEmpty)
    #expect(viewModel.errorMessage != nil)
  }

  @Test func anAddressIsSetAndRemoved() async {
    let repository = repository()
    let viewModel = await model(repository)
    viewModel.addressDraft = "team"

    await viewModel.saveAddress()
    #expect(viewModel.publication?.address == "#team:example.org")

    await viewModel.removeAddress()
    #expect(viewModel.publication?.address == nil)
    #expect(repository.changes == ["address team", "address none"])
  }

  @Test func aTakenAddressKeepsTheTextToTryAgain() async {
    let repository = repository()
    repository.changeResult = .failure(.addressTaken)
    let viewModel = await model(repository)
    viewModel.addressDraft = "team"

    await viewModel.saveAddress()

    #expect(viewModel.errorMessage == "This address is already taken.")
    #expect(viewModel.addressDraft == "team")
    #expect(viewModel.publication?.address == nil)
  }
}
