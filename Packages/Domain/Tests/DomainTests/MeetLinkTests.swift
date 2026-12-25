import Domain
import Foundation
import Testing

/// Meet call links as the Twake clients post them (#92).
struct MeetLinkTests {
  private let base = URL(string: "https://meet.example.org")!

  @Test func aBaseIsHttpsWithoutTrailingSlashQueryOrFragment() {
    #expect(
      MeetLink.base(URL(string: "https://meet.example.org/")!)?.absoluteString
        == "https://meet.example.org")
    #expect(
      MeetLink.base(URL(string: "https://example.org/meet/")!)?.absoluteString
        == "https://example.org/meet")
    #expect(MeetLink.base(URL(string: "http://meet.example.org")!) == nil)
    #expect(MeetLink.base(URL(string: "https://meet.example.org/?room=1")!) == nil)
    #expect(MeetLink.base(URL(string: "https://meet.example.org/#top")!) == nil)
  }

  @Test func aSlugIsThreeFourAndThreeLowercaseLetters() {
    #expect(MeetLink.isSlug("abc-defg-hij"))
    #expect(!MeetLink.isSlug("abc-def-hij"))
    #expect(!MeetLink.isSlug("ABC-defg-hij"))
    #expect(!MeetLink.isSlug("abc-defg-hi1"))
    #expect(!MeetLink.isSlug("abc-defg-hij-klm"))
    #expect(!MeetLink.isSlug("àbc-defg-hij"))
  }

  @Test func aRandomSlugIsASlug() {
    for _ in 0..<50 { #expect(MeetLink.isSlug(MeetLink.randomSlug())) }
    #expect(MeetLink.randomSlug() != MeetLink.randomSlug())
  }

  @Test func aLinkIsTheSlugUnderTheBase() {
    #expect(
      MeetLink.link(slug: "abc-defg-hij", base: base).absoluteString
        == "https://meet.example.org/abc-defg-hij")
    let nested = URL(string: "https://example.org/meet")!
    #expect(
      MeetLink.link(slug: "abc-defg-hij", base: nested).absoluteString
        == "https://example.org/meet/abc-defg-hij")
  }

  @Test func aCallLinkIsOneSlugOnTheSameMeetServer() {
    #expect(MeetLink.callLink("https://meet.example.org/abc-defg-hij", base: base) != nil)
    #expect(MeetLink.callLink("https://MEET.example.org/abc-defg-hij", base: base) != nil)
    #expect(MeetLink.callLink("https://meet.evil.org/abc-defg-hij", base: base) == nil)
    #expect(MeetLink.callLink("http://meet.example.org/abc-defg-hij", base: base) == nil)
    #expect(MeetLink.callLink("https://meet.example.org:8443/abc-defg-hij", base: base) == nil)
    #expect(MeetLink.callLink("https://meet.example.org/abc-defg-hij?x=1", base: base) == nil)
    #expect(MeetLink.callLink("https://meet.example.org/a/abc-defg-hij", base: base) == nil)
    #expect(MeetLink.callLink("https://meet.example.org/not-a-slug", base: base) == nil)
    #expect(MeetLink.callLink("not a link", base: base) == nil)
  }

  @Test func aSlugIsReadUnderABaseWithAPath() {
    let nested = URL(string: "https://example.org/meet")!
    #expect(
      MeetLink.slug(of: URL(string: "https://example.org/meet/abc-defg-hij")!, base: nested)
        == "abc-defg-hij")
    #expect(
      MeetLink.slug(of: URL(string: "https://example.org/abc-defg-hij")!, base: nested) == nil)
  }

  private static let origin = URL(string: "https://meet.example.org")!

  @Test(arguments: [
    ("https", "meet.example.org", 0, true),
    ("https", "MEET.example.org", 443, true),
    ("http", "meet.example.org", 0, false),
    ("https", "meet.example.org", 8443, false),
    ("https", "meet.example.org.evil.org", 0, false),
    ("https", "evil.org", 0, false),
  ])
  func onlyTheMeetOriginIsTheMeetOrigin(scheme: String, host: String, port: Int, same: Bool) {
    #expect(
      MeetLink.isSameOrigin(scheme: scheme, host: host, port: port, base: Self.origin) == same)
  }

  @Test(arguments: [
    ("https://meet.example.org/abc-defg-hij", true, false, MeetLink.Navigation.load),
    ("https://sso.example.org/login", false, false, .load),
    ("https://other.example.org/page", true, false, .openOutside),
    ("https://other.example.org/page", false, true, .openOutside),
    ("https://meet.example.org/help", true, true, .loadInPlace),
    ("mailto:someone@example.org", true, false, .openOutside),
    ("tel:+33123456789", true, false, .openOutside),
    ("mailto:someone@example.org", false, false, .drop),
    ("tel:+33123456789", false, false, .drop),
    ("otherapp://pay", true, false, .drop),
    ("otherapp://pay", false, false, .drop),
    ("itms-services://install", true, true, .drop),
    ("sms:+33123456789", true, false, .drop),
  ])
  func otherLinksOpenOutsideTheCallWindow(
    url: String, isLinkTap: Bool, opensNewWindow: Bool, expected: MeetLink.Navigation
  ) {
    #expect(
      MeetLink.navigation(
        to: URL(string: url)!, from: Self.origin, base: Self.origin, isLinkTap: isLinkTap,
        opensNewWindow: opensNewWindow) == expected)
  }

  @Test(arguments: [
    ("https://meet.example.org/abc-defg-hij", false),
    ("https://meet.example.org/abc-defg-hij/?x=1", false),
    ("https://meet.example.org/feedback", true),
    ("https://meet.example.org/", true),
    ("https://sso.example.org/login", false),
  ])
  func leavingTheRoomPageEndsTheCall(url: String, left: Bool) {
    let room = URL(string: "https://meet.example.org/abc-defg-hij")!
    #expect(MeetLink.hasLeft(room: room, current: URL(string: url)!, base: Self.origin) == left)
  }

  @Test func theSignInProvidersLinksStayInTheWindowUntilItReturnsToMeet() {
    let provider = URL(string: "https://sso.example.org/login")!
    let other = URL(string: "https://idp.other.org/authorize")!
    for opensNewWindow in [false, true] {
      #expect(
        MeetLink.navigation(
          to: other, from: provider, base: Self.origin, isLinkTap: true,
          opensNewWindow: opensNewWindow) != .openOutside)
    }
    let back = URL(string: "https://meet.example.org/abc-defg-hij")!
    #expect(
      MeetLink.navigation(
        to: back, from: other, base: Self.origin, isLinkTap: true, opensNewWindow: false) == .load)
    #expect(
      MeetLink.navigation(
        to: other, from: back, base: Self.origin, isLinkTap: true, opensNewWindow: false)
        == .openOutside)
  }

  @Test(arguments: [
    ("https://meet.example.org/login", true),
    ("https://meet.example.org/api/v1.0/authenticate/", true),
    ("https://meet.example.org/x?client_id=a&response_type=code", true),
    ("https://meet.example.org/feedback", false),
    ("https://meet.example.org/abc-defg-hij", false),
    ("https://meet.example.org/?client_id=a", false),
  ])
  func signInPagesAreRecognised(_ text: String, expected: Bool) throws {
    #expect(MeetLink.isSignIn(try #require(URL(string: text))) == expected)
  }
}
