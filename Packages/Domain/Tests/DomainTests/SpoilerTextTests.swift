import Domain
import Foundation
import Testing

@Suite struct SpoilerTextTests {
  private func message(_ body: TimelineMessage.Body, html: String?) -> TimelineMessage {
    TimelineMessage(
      eventId: "$1", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
      date: Date(timeIntervalSince1970: 0), body: body,
      formatted: html.map { MatrixHTML.attributedString(from: $0) })
  }

  @Test func theHiddenPartBecomesOneWordHoweverItIsStyled() {
    let html = "He is <span data-mx-spoiler>the <b>bat</b> man</span>!"
    #expect(MatrixHTML.spoilerFreeText(of: html) == "He is Spoiler!")
  }

  @Test(arguments: [nil, "<b>plain</b>", "<code>data-mx-spoiler</code>"] as [String?])
  func aTextWithoutSpoilerIsLeftAsItIs(html: String?) {
    #expect(MatrixHTML.spoilerFreeText(of: html) == nil)
  }

  @Test(arguments: [
    TimelineMessage.Body.text("the secret"), .emote("the secret"), .notice("the secret"),
    .image(caption: "the secret"), .video(caption: "the secret"), .audio(caption: "the secret"),
  ])
  func theReadableTextHidesASpoiler(body: TimelineMessage.Body) {
    let shown = message(body, html: "the <span data-mx-spoiler>secret</span>")
    #expect(shown.readableText == "the Spoiler")
  }

  @Test func theReadableTextOfAFileIsStillItsName() {
    let shown = message(
      .file(name: "a.pdf", caption: "the secret"),
      html: "the <span data-mx-spoiler>secret</span>")
    #expect(shown.readableText == "a.pdf")
  }

  @Test func theReadableTextWithoutSpoilerIsThePlainBody() {
    #expect(message(.text("**a**"), html: "<b>a</b>").readableText == "**a**")
  }
}
