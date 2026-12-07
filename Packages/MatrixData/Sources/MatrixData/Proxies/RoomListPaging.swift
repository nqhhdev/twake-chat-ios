import Foundation
import MatrixRustSDK

enum RoomListPageFilter: Equatable, Sendable {
  case joinedAndInvited
  case name(String)
}

protocol RoomListPaging: AnyObject, Sendable {
  func addOnePage()
  func resetToOnePage()
  func apply(_ filter: RoomListPageFilter)
}

final class SDKRoomListPaging: RoomListPaging, @unchecked Sendable {
  private let controller: RoomListDynamicEntriesController

  init(_ controller: RoomListDynamicEntriesController) {
    self.controller = controller
  }

  func addOnePage() { controller.addOnePage() }

  func resetToOnePage() { controller.resetToOnePage() }

  func apply(_ filter: RoomListPageFilter) {
    switch filter {
    case .joinedAndInvited:
      _ = controller.setFilter(kind: .nonLeft)
    case .name(let pattern):
      _ = controller.setFilter(
        kind: .all(filters: [.nonLeft, .fuzzyMatchRoomName(pattern: pattern)]))
    }
  }
}
