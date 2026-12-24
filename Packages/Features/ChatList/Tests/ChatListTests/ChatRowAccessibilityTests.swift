import ChatListTestSupport
import DesignSystem
import Domain
import Testing

@testable import ChatList

@MainActor
struct ChatRowAccessibilityTests {
  private actor Folders: FoldersRepository {
    func load() async throws(FoldersError) -> FolderState {
      FolderState(
        saved: [
          Folder(name: "Work", include: []), Folder(name: "Home", include: []),
        ], roomFolders: ["!a:x": ["Home"]])
    }
    func save(_ shown: [Folder]) async throws(FoldersError) {}
    func apply(_ changes: [FolderTagChange]) async throws(FoldersError) {}
  }

  @Test func aChatRowOffersEveryMenuActionOnce() async {
    let room = RoomSummary(
      id: "!a:x", name: "A", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      mentionCount: 0, isMuted: false)
    let viewModel = ChatListViewModel(
      repository: FakeRoomListRepository(), folders: Folders(), logOut: { true })
    await viewModel.loadFolders()

    let sections = ChatListScreen(viewModel: viewModel).menuSections(room)

    #expect(
      ContextMenuEntry.spoken(sections).map(\.spokenTitle).sorted() == [
        "Low priority", "Move to folder: Work", "New Folder", "Open", "Remove from folder: Home",
        "Select",
      ])
  }
}
