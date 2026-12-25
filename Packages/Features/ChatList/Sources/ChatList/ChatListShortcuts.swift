import Domain

extension ChatListViewModel {
  public var shownChatIds: [String] { shownChats.map(\.id) }

  public var shownChats: [RoomSummary] {
    let shown =
      filter == .favourites ? favouriteRooms : favouriteRooms + otherRooms + lowPriorityRooms
    return shown.filter { !$0.isSpace }
  }

  public var listTitles: [String] {
    guard case .loaded = state, !showsNoResults else { return [] }
    return Filter.allCases.map(\.title) + userFolders.map(\.title)
  }

  public func selectList(at index: Int) {
    let filters = Filter.allCases
    if filters.indices.contains(index) {
      select(filters[index])
    } else if userFolders.indices.contains(index - filters.count) {
      selectFolder(userFolders[index - filters.count])
    }
  }
}
