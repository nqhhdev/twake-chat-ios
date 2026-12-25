import ChatListTestSupport
import DesignSystem
import Domain
import DomainTestSupport
import SwiftUI
import Testing
import UIKit

@testable import ChatList

@MainActor
@Suite(.serialized)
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

  private func element(
    _ identifier: String, in object: NSObject, seen: inout [ObjectIdentifier: NSObject]
  ) -> NSObject? {
    guard seen.updateValue(object, forKey: ObjectIdentifier(object)) == nil else { return nil }
    let selector = NSSelectorFromString("accessibilityIdentifier")
    if object.responds(to: selector),
      object.perform(selector)?.takeUnretainedValue() as? String == identifier
    {
      return object
    }
    var children = (object.accessibilityElements as? [NSObject]) ?? []
    if children.isEmpty {
      let count = object.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
      }
    }
    children += (object as? UIView)?.subviews ?? []
    for child in children {
      if let found = element(identifier, in: child, seen: &seen) { return found }
    }
    return nil
  }

  private func actions(hasPreview: Bool = true) async throws -> [String] {
    try setAutomation(true)
    defer { try? setAutomation(false) }
    let room = RoomSummary(
      id: "!a:x", name: "A", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil,
      mentionCount: 0, isMuted: false)
    var previews: (@MainActor (String) -> any TimelineRepository)?
    if hasPreview { previews = { _ in PreviewTimeline() } }
    let viewModel = ChatListViewModel(
      repository: FakeRoomListRepository(), previewTimeline: previews,
      folders: Folders(), logOut: { true })
    await viewModel.loadFolders()
    let row = ChatListScreen(viewModel: viewModel).roomButton(room)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    window.rootViewController = UIHostingController(rootView: List { row })
    window.isHidden = false
    defer { window.isHidden = true }
    var names: [String] = []
    await waitUntil {
      try? await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      var seen: [ObjectIdentifier: NSObject] = [:]
      let hosted = element(A11yIdentifiers.chatList.room("A"), in: window, seen: &seen)
      names = hosted?.accessibilityCustomActions?.map(\.name) ?? []
      return !names.isEmpty
    }
    return names.sorted()
  }

  private static let menuActions = [
    "Low priority", "Move to folder: Work", "New Folder", "Open", "Remove from folder: Home",
    "Select",
  ]

  @Test func aChatRowOffersEveryMenuActionOnce() async throws {
    let names = try await actions()

    #expect(names == Self.menuActions)
  }

  @Test func aChatRowWithoutAPreviewOffersTheSameActions() async throws {
    let names = try await actions(hasPreview: false)

    #expect(names == Self.menuActions)
  }
}
