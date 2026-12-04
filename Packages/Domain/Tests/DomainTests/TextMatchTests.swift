import Domain
import Testing

struct TextMatchTests {
  @Test func vietnameseDiacriticsAndDMatchAPlainQuery() {
    #expect(TextMatch.fold("Đà Nẵng") == "da nang")
    #expect(TextMatch.contains("Đà Nẵng", query: "da nang"))
    #expect(TextMatch.contains("Hà Nội", query: "ha noi"))
    #expect(TextMatch.contains("Đường", query: "duong"))
    #expect(!TextMatch.contains("Hà Nội", query: "sai gon"))
  }

  @Test func anEmptyQueryMatchesEverything() {
    #expect(TextMatch.contains("Đà Nẵng", query: ""))
    #expect(TextMatch.contains("Đà Nẵng", query: "   ") == false)
  }
}
