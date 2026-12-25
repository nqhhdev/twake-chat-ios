public struct MemberDirectory: Sendable {
  public static let largeRoom = 1000

  private struct Entry: Sendable {
    let member: RoomMember
    let keys: [String]
    let starts: [String]
  }

  private let entries: [Entry]
  private let isLarge: Bool

  public init(_ members: [RoomMember]) {
    let isLarge = members.count > Self.largeRoom
    self.isLarge = isLarge
    entries = members.map { member in
      let name = TextMatch.fold(member.name)
      let id = TextMatch.fold(member.id)
      guard isLarge else { return Entry(member: member, keys: [name, id], starts: []) }
      let words = name.indices.dropFirst()
        .filter { name[name.index(before: $0)] == " " && name[$0] != " " }
        .map { String(name[$0...]) }
      return Entry(
        member: member, keys: [name, id],
        starts: [name, id, String(id.drop { $0 == "@" })] + words)
    }
  }

  public func search(_ query: String) -> [RoomMember] {
    let needle = TextMatch.fold(query)
    return first(.max) { needle.isEmpty || $0.keys.contains { $0.contains(needle) } }
  }

  public func suggestions(_ query: String, limit: Int) -> [RoomMember] {
    let needle = TextMatch.fold(query)
    return first(limit) { entry in
      if needle.isEmpty { return true }
      return isLarge
        ? entry.starts.contains { $0.hasPrefix(needle) }
        : entry.keys.contains { $0.contains(needle) }
    }
  }

  private func first(_ limit: Int, where matches: (Entry) -> Bool) -> [RoomMember] {
    var found: [RoomMember] = []
    for entry in entries {
      guard found.count < limit else { break }
      if matches(entry) { found.append(entry.member) }
    }
    return found
  }
}
