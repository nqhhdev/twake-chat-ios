import Domain
import Testing

@testable import MatrixData

struct EditContentTests {
  @Test func removingACaptionSendsNoneAndMentionsNobody() {
    #expect(EditContent.make(.caption(nil)) == .caption(.init()))
  }

  @Test func aPlainCaptionHasNoHtml() {
    #expect(EditContent.make(.caption("Sea & sun")) == .caption(.init(text: "Sea & sun")))
  }

  @Test func aMentionInACaptionIsListedAndLinked() {
    let text = "[Bob](https://matrix.to/#/@bob:example.org) @room"
    #expect(
      EditContent.make(.caption(text))
        == .caption(
          .init(
            text: text,
            html: "<a href=\"https://matrix.to/#/@bob:example.org\">Bob</a> @room",
            userIds: ["@bob:example.org"], mentionsRoom: true)))
  }

  @Test func textAndEmoteKeepTheirKind() {
    #expect(EditContent.make(.text("hi")) == .message("hi", isEmote: false))
    #expect(EditContent.make(.emote("waves")) == .message("waves", isEmote: true))
  }
}
