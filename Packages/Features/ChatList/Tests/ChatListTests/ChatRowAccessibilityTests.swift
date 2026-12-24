import ChatListTestSupport
import DesignSystem
import Domain
import SwiftUI
import Testing
import UIKit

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

  private func setAutomation(_ isOn: Bool) throws {
    let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
    let library = try #require(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW))
    let symbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
    typealias Setter = @convention(c) (Int32) -> Void
    unsafeBitCast(symbol, to: Setter.self)(isOn ? 1 : 0)
  }

  private func element(_ identifier: String, in object: NSObject, depth: Int = 0) -> NSObject? {
    let selector = NSSelectorFromString("accessibilityIdentifier")
    if object.responds(to: selector),
      object.perform(selector)?.takeUnretainedValue() as? String == identifier
    {
      return object
    }
    guard depth < 60 else { return nil }
    var children = (object.accessibilityElements as? [NSObject]) ?? []
    if children.isEmpty {
      let count = object.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
      }
    }
    children += (object as? UIView)?.subviews ?? []
    for child in children {
      if let found = element(identifier, in: child, depth: depth + 1) { return found }
    }
    return nil
  }

  private func actions() async throws -> [String] {
    try setAutomation(true)
    defer { try? setAutomation(false) }
    let room = RoomSummary(
      id: "!a:x", name: "A", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      mentionCount: 0, isMuted: false)
    let repository = FakeRoomListRepository()
    let viewModel = ChatListViewModel(
      repository: repository, previewTimeline: { _ in PreviewTimeline() }, folders: Folders(),
      logOut: { true })
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    window.rootViewController = UIHostingController(
      rootView: NavigationStack { ChatListScreen(viewModel: viewModel) })
    window.isHidden = false
    defer {
      window.isHidden = true
      repository.finish()
    }
    var names: [String] = []
    for turn in 0..<20_000 where names.isEmpty {
      if repository.isStarted, turn % 100 == 0 { repository.send([room]) }
      window.layoutIfNeeded()
      await Task.yield()
      if viewModel.userFolders.count == 2, turn % 100 == 99 {
        let row = element(A11yIdentifiers.chatList.room("A"), in: window)
        names = row?.accessibilityCustomActions?.map(\.name) ?? []
      }
    }
    try #require(!names.isEmpty)
    return names.sorted()
  }

  @Test func aChatRowOffersEveryMenuActionOnce() async throws {
    let names = try await actions()

    #expect(
      names == [
        "Low priority", "Move to folder: Work", "New Folder", "Open", "Remove from folder: Home",
        "Select",
      ])
  }
}
