import Domain

struct ChatListSections: Equatable {
  var visibleRooms: [RoomSummary] = []
  var invites: [RoomSummary] = []
  var joinedRooms: [RoomSummary] = []
  var favouriteRooms: [RoomSummary] = []
  var otherRooms: [RoomSummary] = []
  var lowPriorityRooms: [RoomSummary] = []
  var allJoinedRooms: [RoomSummary] = []
  var roomsById: [String: RoomSummary] = [:]
  var spaceUnreadById: [String: SpaceUnread] = [:]
  var inbox: [RoomSummary] = []
  var mentioned: [RoomSummary] = []
  var hasActivity = false
  var mentionTotal = 0

  var identity: [String] {
    invites.map(\.id) + favouriteRooms.map(\.id) + otherRooms.map(\.id) + lowPriorityRooms.map(\.id)
  }

  struct FoldedName: Equatable {
    var key: String
  }

  struct RoomIndex: Equatable {
    var rooms: [RoomSummary] = []
    var allJoinedRooms: [RoomSummary] = []
    var roomsById: [String: RoomSummary] = [:]
    var spaceUnreadById: [String: SpaceUnread] = [:]
    var foldedNames: [FoldedName] = []

    static func make(state: ChatListViewModel.State, unloadedUnread: [RoomSummary] = [])
      -> RoomIndex
    {
      guard case .loaded(let rooms) = state else { return RoomIndex() }
      var index = RoomIndex()
      index.rooms = rooms
      index.allJoinedRooms.reserveCapacity(rooms.count)
      index.roomsById.reserveCapacity(rooms.count)
      index.foldedNames.reserveCapacity(rooms.count)
      for room in rooms {
        if !room.isInvite {
          index.allJoinedRooms.append(room)
          index.roomsById[room.id] = room
        }
        index.foldedNames.append(FoldedName(name: room.name))
      }
      let unloaded = unloadedUnread.filter { index.roomsById[$0.id] == nil }
      let counted = index.allJoinedRooms + unloaded
      for room in index.allJoinedRooms where room.isSpace {
        index.spaceUnreadById[room.id] = SpaceUnread.of(room, in: counted)
      }
      return index
    }
  }

  static func matches(folded: FoldedName, needle: String) -> Bool {
    needle.isEmpty || folded.key.contains(needle)
  }

  static func partition(
    rooms: [RoomSummary],
    foldedNames: [FoldedName],
    query: String,
    included: (RoomSummary) -> Bool
  ) -> ChatListSections {
    let text = query.trimmingCharacters(in: .whitespaces)
    let filtering = !text.isEmpty
    let needle = TextMatch.fold(text)
    let useFolds = foldedNames.count == rooms.count
    var matched: [RoomSummary] = []
    if filtering { matched.reserveCapacity(rooms.count) }
    var joined: [RoomSummary] = []
    joined.reserveCapacity(rooms.count)
    var favourites: [RoomSummary] = []
    var others: [RoomSummary] = []
    var lowPriority: [RoomSummary] = []
    var invites: [RoomSummary] = []
    var inbox: [RoomSummary] = []
    var mentioned: [RoomSummary] = []
    var mentionTotal = 0

    for (index, room) in rooms.enumerated() {
      if filtering {
        let matches =
          useFolds
          ? Self.matches(folded: foldedNames[index], needle: needle)
          : TextMatch.contains(room.name, query: text)
        guard matches else { continue }
        matched.append(room)
      }
      if room.isInvite {
        invites.append(room)
        continue
      }
      guard included(room) else { continue }
      joined.append(room)
      if room.isFavourite {
        favourites.append(room)
      } else if room.isLowPriority {
        lowPriority.append(room)
      } else {
        others.append(room)
      }
      if room.isUnread, !room.isSpace { inbox.append(room) }
      if room.mentionCount > 0 {
        mentioned.append(room)
        mentionTotal += room.mentionCount
      }
    }

    var sections = ChatListSections()
    sections.visibleRooms = filtering ? matched : rooms
    sections.invites = invites
    sections.joinedRooms = joined
    sections.favouriteRooms = favourites
    sections.otherRooms = others
    sections.lowPriorityRooms = lowPriority
    sections.inbox = inbox
    sections.mentioned = mentioned
    sections.hasActivity = !inbox.isEmpty
    sections.mentionTotal = mentionTotal
    return sections
  }
}

extension ChatListSections.FoldedName {
  init(name: String) {
    key = TextMatch.fold(name)
  }
}
