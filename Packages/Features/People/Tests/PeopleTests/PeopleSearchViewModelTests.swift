import Domain
import PeopleTestSupport
import Testing

@testable import People

@MainActor
struct PeopleSearchViewModelTests {
  private let alice = Person(id: "@alice:example.org", displayName: "Alice")
  private let bob = Person(id: "@bob:example.org", displayName: "Bob")

  private func viewModel(
    _ repository: FakePeopleRepository, mode: PeopleSearchViewModel.Mode = .direct,
    opened: @escaping @MainActor (String, String) -> Void = { _, _ in }
  ) -> PeopleSearchViewModel {
    PeopleSearchViewModel(
      mode: mode, repository: repository, debounce: .seconds(60), onOpen: opened)
  }

  private let federated = PublicGroupOption(serverName: "example.org", federates: true)
  private let closed = PublicGroupOption(serverName: "example.org", federates: false)
  private let carol = Person(id: "@carol:elsewhere.org", displayName: "Carol")

  private func groupModel(_ repository: FakePeopleRepository) async -> PeopleSearchViewModel {
    let viewModel = viewModel(repository, mode: .group)
    await viewModel.loadPublicGroupOption()
    viewModel.groupName = "Team"
    await viewModel.tap(alice)
    return viewModel
  }

  @Test func thePublicSwitchIsHiddenAndTheGroupPrivateWhenTheServerDoesNotOfferIt() async {
    let repository = FakePeopleRepository()
    let viewModel = await groupModel(repository)
    viewModel.isPublicGroup = true

    await viewModel.createGroup()

    #expect(!viewModel.offersPublicGroup)
    #expect(repository.createdPublicGroups.isEmpty)
    #expect(repository.createdGroups.map(\.name) == ["Team"])
  }

  @Test func aPublicDraftCreatesAPublicGroup() async {
    let repository = FakePeopleRepository()
    repository.publicOption = federated
    let viewModel = await groupModel(repository)
    viewModel.isPublicGroup = true

    await viewModel.createGroup()

    #expect(repository.createdPublicGroups.map(\.name) == ["Team"])
    #expect(repository.createdGroups.isEmpty)
  }

  @Test func turningTheSwitchOffAgainAfterAFailureCreatesAPrivateGroup() async {
    let repository = FakePeopleRepository()
    repository.publicOption = federated
    let viewModel = await groupModel(repository)
    viewModel.isPublicGroup = true
    repository.fails = true
    await viewModel.createGroup()
    #expect(viewModel.isPublicGroup)

    repository.fails = false
    viewModel.isPublicGroup = false
    await viewModel.createGroup()

    #expect(repository.createdPublicGroups.isEmpty)
    #expect(repository.createdGroups.count == 1)
  }

  @Test func theSwitchResetsWhenTheServerStopsOfferingPublicGroups() async {
    let repository = FakePeopleRepository()
    repository.publicOption = federated
    let viewModel = await groupModel(repository)
    viewModel.isPublicGroup = true

    repository.publicOption = nil
    await viewModel.loadPublicGroupOption()

    #expect(!viewModel.isPublicGroup)
  }

  @Test func aClosedPublicGroupIsNotCreatedWhileSomeoneFromAnotherServerIsPicked() async {
    let repository = FakePeopleRepository()
    repository.publicOption = closed
    let viewModel = await groupModel(repository)
    await viewModel.tap(carol)
    viewModel.isPublicGroup = true

    #expect(viewModel.peopleWhoCannotJoin == [carol])
    #expect(!viewModel.canCreateGroup)
    await viewModel.createGroup()
    #expect(repository.createdPublicGroups.isEmpty)
    #expect(repository.createdGroups.isEmpty)
    #expect(viewModel.selected == [alice, carol])

    await viewModel.tap(carol)
    await viewModel.createGroup()
    #expect(repository.createdPublicGroups.map(\.userIds) == [[alice.id]])
  }

  @Test func peopleFromOtherServersCanBeInvitedWhenTheGroupFederatesOrIsPrivate() async {
    let repository = FakePeopleRepository()
    repository.publicOption = federated
    let viewModel = await groupModel(repository)
    await viewModel.tap(carol)
    viewModel.isPublicGroup = true
    #expect(viewModel.peopleWhoCannotJoin.isEmpty)

    repository.publicOption = closed
    await viewModel.loadPublicGroupOption()
    viewModel.isPublicGroup = false
    #expect(viewModel.peopleWhoCannotJoin.isEmpty)
    #expect(viewModel.canCreateGroup)
  }

  @Test func searchingShowsThePeopleFound() async {
    let repository = FakePeopleRepository()
    repository.people = [alice, bob]
    let viewModel = viewModel(repository)
    viewModel.query = "ali"
    await viewModel.search()
    #expect(viewModel.results == [alice])
  }

  @Test func anEmptySearchClearsTheResultsWithoutAsking() async {
    let repository = FakePeopleRepository()
    let viewModel = viewModel(repository)
    viewModel.query = "  "
    await viewModel.search()
    #expect(viewModel.results.isEmpty)
    #expect(repository.searches.isEmpty)
  }

  @Test func aTapInDirectModeOpensTheChat() async {
    let repository = FakePeopleRepository()
    var opened: (String, String)?
    let viewModel = viewModel(repository) { opened = ($0, $1) }
    repository.existingDirects = ["@alice:example.org": "!dm-@alice:example.org"]
    await viewModel.tap(alice)
    #expect(repository.directs.isEmpty)
    #expect(opened?.0 == "!dm-@alice:example.org")
    #expect(opened?.1 == "Alice")
    #expect(viewModel.draftChat == nil)
  }

  @Test func aTapOnSomeoneNewDraftsAChatAndTheFirstMessageCreatesIt() async {
    let repository = FakePeopleRepository()
    var opened: (String, String)?
    let viewModel = viewModel(repository) { opened = ($0, $1) }

    await viewModel.tap(alice)

    #expect(viewModel.draftChat == alice)
    #expect(repository.directs.isEmpty)
    #expect(repository.startedDirects.isEmpty)
    #expect(opened == nil)
    #expect(!viewModel.canSendDraft)

    viewModel.draftText = "  Hello Alice  "
    await viewModel.sendDraft()

    #expect(repository.startedDirects.map(\.userId) == ["@alice:example.org"])
    #expect(repository.startedDirects.map(\.message) == ["Hello Alice"])
    #expect(opened?.0 == "!dm-@alice:example.org")
    #expect(viewModel.draftChat == nil)
  }

  @Test func aDraftStartedElsewhereCreatesTheChatWithItsFirstMessage() async {
    let repository = FakePeopleRepository()
    var opened: (String, String)?
    let viewModel = viewModel(repository) { opened = ($0, $1) }
    viewModel.draft(with: alice)
    #expect(viewModel.draftChat == alice)
    viewModel.draftText = "Hi"
    await viewModel.sendDraft()
    #expect(repository.startedDirects.map(\.message) == ["Hi"])
    #expect(opened?.0 == "!dm-@alice:example.org")
  }

  @Test func leavingADraftChatCreatesNothing() async {
    let repository = FakePeopleRepository()
    let viewModel = viewModel(repository)
    await viewModel.tap(alice)
    viewModel.draftText = "Hello"
    viewModel.discardDraft()
    #expect(viewModel.draftChat == nil)
    #expect(repository.startedDirects.isEmpty)
    #expect(repository.directs.isEmpty)
  }

  @Test func aGroupNeedsPeopleAndANameThenOpens() async {
    let repository = FakePeopleRepository()
    var openedName: String?
    let viewModel = viewModel(repository, mode: .group) { openedName = $1 }
    await viewModel.tap(alice)
    await viewModel.tap(bob)
    await viewModel.tap(bob)
    #expect(viewModel.selected == [alice])
    #expect(!viewModel.canCreateGroup)
    viewModel.groupName = " Team "
    #expect(viewModel.canCreateGroup)
    await viewModel.createGroup()
    #expect(repository.createdGroups.first?.name == "Team")
    #expect(repository.createdGroups.first?.userIds == ["@alice:example.org"])
    #expect(openedName == "Team")
  }

  @Test func switchingModeClearsTheSelection() async {
    let viewModel = viewModel(FakePeopleRepository(), mode: .group)
    await viewModel.tap(alice)
    viewModel.switchMode(.direct)
    #expect(viewModel.selected.isEmpty)
  }

  @Test func failuresShowAMessage() async {
    let repository = FakePeopleRepository()
    repository.fails = true
    let viewModel = viewModel(repository)
    await viewModel.tap(alice)
    viewModel.draftText = "Hello"
    await viewModel.sendDraft()
    #expect(viewModel.errorMessage == "Could not start the chat. Please try again.")
    #expect(viewModel.draftChat == alice)
  }

  @Test func inviteModePicksPeopleAndInvitesThem() async {
    var invited: [String] = []
    let viewModel = PeopleSearchViewModel(
      mode: .invite, repository: FakePeopleRepository(), debounce: .seconds(60),
      onOpen: { _, _ in },
      invite: { ids in
        invited = ids
        return []
      })
    await viewModel.tap(alice)
    await viewModel.tap(bob)
    await viewModel.inviteSelected()
    #expect(invited == ["@alice:example.org", "@bob:example.org"])
    #expect(viewModel.didInvite)
  }

  @Test func aFailedInviteKeepsThePickAndShowsAnError() async {
    let viewModel = PeopleSearchViewModel(
      mode: .invite, repository: FakePeopleRepository(), debounce: .seconds(60),
      onOpen: { _, _ in }, invite: { ids in ids })
    await viewModel.tap(alice)
    await viewModel.inviteSelected()
    #expect(!viewModel.didInvite)
    #expect(viewModel.selected == [alice])
    #expect(viewModel.errorMessage == "Could not invite. Please try again.")
  }

  @Test func aPartlyFailedInviteKeepsOnlyThePeopleStillToInvite() async {
    let viewModel = PeopleSearchViewModel(
      mode: .invite, repository: FakePeopleRepository(), debounce: .seconds(60),
      onOpen: { _, _ in }, invite: { _ in ["@bob:example.org"] })
    await viewModel.tap(alice)
    await viewModel.tap(bob)
    await viewModel.inviteSelected()
    #expect(!viewModel.didInvite)
    #expect(viewModel.selected == [bob])
    #expect(viewModel.errorMessage?.hasSuffix("The others were invited.") == true)
  }
}

@MainActor
struct BroadcastCreationTests {
  private let alice = Person(id: "@alice:example.org", displayName: "Alice")

  @Test func theAddressFollowsTheNameUntilItIsEditedThenTheBroadcastOpens() async {
    let repository = FakePeopleRepository()
    var openedName: String?
    let viewModel = PeopleSearchViewModel(
      mode: .broadcast, repository: repository, debounce: .seconds(60),
      onOpen: { openedName = $1 })
    viewModel.broadcast.name = "Product News"
    #expect(viewModel.broadcast.slug == "product-news")
    viewModel.isSlugEdited = true
    viewModel.broadcast.slug = "news"
    viewModel.broadcast.name = "Product News 2026"
    #expect(viewModel.broadcast.slug == "news")

    await viewModel.tap(alice)
    #expect(viewModel.canCreateBroadcast)
    await viewModel.createBroadcast()

    #expect(repository.createdBroadcasts.first?.draft.slug == "news")
    #expect(repository.createdBroadcasts.first?.userIds == ["@alice:example.org"])
    #expect(openedName == "Product News 2026")
  }

  @Test func aFailureSaysTheAddressMayBeTaken() async {
    let repository = FakePeopleRepository()
    repository.fails = true
    let viewModel = PeopleSearchViewModel(
      mode: .broadcast, repository: repository, debounce: .seconds(60), onOpen: { _, _ in })
    viewModel.broadcast.name = "News"
    await viewModel.createBroadcast()
    #expect(viewModel.errorMessage == "Could not create the Broadcast. Its address may be taken.")
  }
}
