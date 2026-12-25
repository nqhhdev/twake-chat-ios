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

  @Test func anAddressOfAnotherServerIsShownWholeAndNothingIsWrittenUnasked() async {
    let repository = repository(address: "#team:elsewhere.org")
    let viewModel = await model(repository)

    #expect(viewModel.publication?.address == "#team:elsewhere.org")
    #expect(viewModel.addressDraft.isEmpty)
    #expect(!viewModel.canSaveAddress)
    await viewModel.saveAddress()
    #expect(repository.changes.isEmpty)
    #expect(viewModel.errorMessage == nil)
  }

  @Test func anOwnAddressFillsTheDraftAndSavingItAgainWritesNothing() async {
    let repository = repository(address: "#team:example.org")
    let viewModel = await model(repository)

    #expect(viewModel.addressDraft == "team")
    #expect(!viewModel.canSaveAddress)
    await viewModel.saveAddress()
    #expect(repository.changes.isEmpty)
  }

  @Test func aTooLongAddressSaysItIsTooLong() async {
    let repository = repository()
    let viewModel = await model(repository)
    viewModel.addressDraft = String(repeating: "a", count: RoomAddress.byteLimit)

    await viewModel.saveAddress()

    #expect(viewModel.errorMessage == "This address is too long.")
    #expect(repository.changes.isEmpty)
  }

  @Test func aChangeThatComesDuringAWriteIsReadAfterIt() async {
    let repository = repository()
    let viewModel = await model(repository)
    repository.duringWrite = {
      repository.currentPublication?.address = "#other:example.org"
      await viewModel.load()
    }

    await viewModel.setListed(true, for: details())

    #expect(viewModel.publication?.listing == .listed)
    #expect(viewModel.publication?.address == "#other:example.org")
  }

  @Test func aFailedLoadCanBeTriedAgain() async {
    let repository = repository()
    repository.publicationFails = true
    let viewModel = await model(repository)
    #expect(viewModel.loadFailed)

    repository.publicationFails = false
    await viewModel.load()

    #expect(!viewModel.loadFailed)
    #expect(viewModel.publication?.listing == .unlisted)
  }
}
