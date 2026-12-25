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

  @Test(arguments: [
    "a <span data-mx-spoiler>one<br>two</span> b",
    "a <span data-mx-spoiler><blockquote>one<br>two</blockquote><ul><li>three</li></ul></span> b",
  ])
  func aSpoilerOverSeveralLinesIsOneWord(html: String) {
    #expect(MatrixHTML.spoilerFreeText(of: html)?.components(separatedBy: "Spoiler").count == 2)
  }

  @Test func twoSpoilersStayTwoWords() {
    let html = "<span data-mx-spoiler>a</span> <span data-mx-spoiler>b</span>"
    #expect(MatrixHTML.spoilerFreeText(of: html) == "Spoiler Spoiler")
  }

  @Test func theStoredTextCarriesAMarkInsteadOfAWord() {
    let shown = message(.text("a b"), html: "a <span data-mx-spoiler>b</span>")
    #expect(shown.markedText == "a \u{1}")
    #expect(SpoilerMark.localizing("a \u{1}") == "a Spoiler")
    #expect(message(.text("a"), html: nil).markedText == nil)
  }

  @Test func aMarkInTheIncomingTextNeverBecomesTheWord() {
    let shown = message(.text("x\u{1}y b"), html: "x\u{1}y <span data-mx-spoiler>b</span>")
    #expect(shown.readableText == "xy Spoiler")
    #expect(message(.text("x\u{1}y"), html: nil).readableText == "x\u{1}y")
  }

  @Test func linksAreTakenFromOutsideTheSpoilerOnly() {
    let html = """
      <span data-mx-spoiler>https://hidden.example</span> <a href="https://x.example">docs</a> \
      see https://y.example
      """
    let source = message(.text("plain"), html: html).linkSource("plain")
    #expect(!source.contains("hidden.example"))
    #expect(source.contains("https://x.example"))
    #expect(source.contains("https://y.example"))
    #expect(message(.text("plain"), html: "<b>plain</b>").linkSource("plain") == "plain")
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
