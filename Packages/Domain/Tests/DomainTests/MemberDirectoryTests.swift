import Domain
import Testing

@Suite struct MemberDirectoryTests {
  private func member(_ id: String, _ name: String?) -> RoomMember {
    RoomMember(id: id, displayName: name, membership: .joined)
  }

  private func large(_ extra: [RoomMember]) -> MemberDirectory {
    let fill = (0..<MemberDirectory.largeRoom).map { member("@u\($0):example.org", "User \($0)") }
    return MemberDirectory(fill + extra)
  }

  @Test func matchesNamesAndIdsIgnoringCaseAndAccents() {
    let directory = MemberDirectory([
      member("@duc:example.org", "Đức Trần"), member("@bob:example.org", "Bob"),
    ])
    #expect(directory.suggestions("duc tr", limit: 6).map(\.id) == ["@duc:example.org"])
    #expect(directory.suggestions("BOB:EX", limit: 6).map(\.id) == ["@bob:example.org"])
    #expect(directory.suggestions("uc", limit: 6).map(\.id) == ["@duc:example.org"])
    #expect(directory.suggestions("", limit: 6).count == 2)
    #expect(directory.search("uc").map(\.id) == ["@duc:example.org"])
  }

  @Test func keepsTheOrderAndStopsAtTheLimit() {
    let directory = MemberDirectory((0..<10).map { member("@u\($0):example.org", "User \($0)") })
    #expect(directory.suggestions("user", limit: 3).map(\.name) == ["User 0", "User 1", "User 2"])
  }

  @Test func aLargeRoomMatchesTheStartOfTheNameOfAWordOrOfTheId() {
    let directory = large([member("@zed:example.org", "Nguyễn Văn An")])
    for query in ["nguyen v", "van", "an", "zed", "@zed"] {
      let found = directory.suggestions(query, limit: .max).map(\.id)
      #expect(found.contains("@zed:example.org"), "\(query)")
    }
    #expect(directory.suggestions("guyen", limit: 6).isEmpty)
    #expect(directory.search("guyen").map(\.id) == ["@zed:example.org"])
    #expect(directory.suggestions("user", limit: 6).count == 6)
  }
}
