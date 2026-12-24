import Domain
import Foundation
import Testing

@testable import MatrixData

struct NamePatternsTests {
  private func normalized(_ text: String) -> String {
    String(
      String.UnicodeScalarView(
        text.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
          $0.properties.generalCategory != .nonspacingMark
        })
    ).lowercased()
  }

  private func serverMatches(_ name: String, query: String) -> Bool {
    let name = normalized(name)
    return switch NamePatterns(query) {
    case .any(let variants): variants.contains { name.contains(normalized($0)) }
    case .all(let segments): segments.allSatisfy { name.contains(normalized($0)) }
    }
  }

  @Test(arguments: [
    ("Đội Marketing", "doi"), ("Đội Marketing", "đội"), ("Đội Marketing", "DOI"),
    ("Đội Marketing", "ĐỘI"), ("Doi Marketing", "đội"), ("Đường đi đến đích", "duong di den dich"),
    ("Đường đi đến đích", "Đường đi đến đích"), ("Duong di den dich", "đường đi đến đích"),
    ("Đông đủ đầy đàn đúng đắn", "dong du day dan dung dan"),
  ])
  func anUnloadedRoomMatchesLikeALoadedOne(name: String, query: String) {
    #expect(TextMatch.contains(name, query: query))
    #expect(serverMatches(name, query: query))
  }

  @Test func theVariantsStayFew() {
    #expect(NamePatterns("harbour") == .any(["harbour"]))
    #expect(NamePatterns("Đi") == .any(["di", "đi"]))
    #expect(NamePatterns("dad") == .any(["dad", "dađ", "đad", "đađ"]))
    #expect(NamePatterns("dddddxd") == .all(["x"]))
  }

  @Test func theNameFilterKeepsLeftRoomsOut() {
    guard case .all(let filters) = RoomListProxy.nameFilter("harbour"), filters.count == 2,
      case .nonLeft = filters[0], case .any(let variants) = filters[1], variants.count == 1,
      case .normalizedMatchRoomName(let pattern) = variants[0]
    else {
      Issue.record("unexpected filter")
      return
    }
    #expect(pattern == "harbour")
  }
}
