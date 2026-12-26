import Domain
import Foundation
import Testing

struct PublicPageTests {
  private let base = URL(string: "https://pages.example.org")!

  private func capabilities(build: String?, announced: Bool = true) -> ServerCapabilities {
    ServerCapabilities(
      twakeChat: .init(
        sideService: announced ? URL(string: "https://side.example.org") : nil),
      build: BuildServices(publicPagesURL: build.flatMap(URL.init(string:))))
  }

  @Test func thePagesNeedAnHttpsBuildSettingAndAnAnnouncedService() {
    #expect(capabilities(build: "https://pages.example.org").publicPagesURL == base)
    #expect(capabilities(build: nil).publicPagesURL == nil)
    #expect(capabilities(build: "").publicPagesURL == nil)
    #expect(capabilities(build: "http://pages.example.org").publicPagesURL == nil)
    #expect(capabilities(build: "https://pages.example.org?a=1").publicPagesURL == nil)
    let unannounced = capabilities(build: "https://pages.example.org", announced: false)
    #expect(unannounced.publicPagesURL == nil)
  }

  @Test func theLinkUsesTheAddressOfThisServerElseTheEscapedRoomId() {
    func link(_ alias: String?, roomId: String = "!a/b?c#d:example.org") -> String? {
      PublicPage.link(base: base, alias: alias, roomId: roomId, serverName: "example.org")?
        .absoluteString
    }
    let byId = "https://pages.example.org/b/!a%2Fb%3Fc%23d%3Aexample.org"
    #expect(link("#news-1:example.org") == "https://pages.example.org/b/news-1")
    #expect(link(nil) == byId)
    #expect(link("#News:example.org") == byId)
    #expect(link("#../x:example.org") == byId)
    #expect(link("#news:elsewhere.org") == byId)
    #expect(link("#\(String(repeating: "a", count: 65)):example.org") == byId)
  }

  @Test func aTrailingSlashAndAPathOfTheServiceAreKept() {
    let link = PublicPage.link(
      base: URL(string: "https://example.org/pages/")!, alias: nil, roomId: "!abc",
      serverName: "example.org")
    #expect(link?.absoluteString == "https://example.org/pages/b/!abc")
  }

  @Test func onlyAnOpenUnencryptedChannelIsOffered() {
    func offered(
      isDirect: Bool = false, isSpace: Bool = false, isUnencrypted: Bool? = true,
      joinRule: RoomDetails.JoinRule? = .public,
      history: RoomDetails.HistoryVisibility? = .worldReadable
    ) -> Bool? {
      PublicPage.isOffered(
        isDirect: isDirect, isSpace: isSpace, isUnencrypted: isUnencrypted,
        joinRule: joinRule, historyVisibility: history)
    }
    #expect(offered() == true)
    #expect(offered(isDirect: true) == false)
    #expect(offered(isSpace: true) == false)
    #expect(offered(isUnencrypted: false) == false)
    #expect(offered(isUnencrypted: nil) == nil)
    #expect(offered(isUnencrypted: nil, joinRule: .invite) == false)
    #expect(offered(joinRule: .invite) == false)
    #expect(offered(joinRule: nil) == false)
    #expect(offered(history: .shared) == false)
    #expect(offered(history: nil) == false)
  }

  @Test func onlyAMissingEventMeansOff() {
    #expect(PublicPage.isEnabled(status: 404, content: ["errcode": "M_NOT_FOUND"]) == false)
    #expect(PublicPage.isEnabled(status: 404, content: ["errcode": "M_UNRECOGNIZED"]) == nil)
    #expect(PublicPage.isEnabled(status: 404, content: ["errcode": "M_UNKNOWN"]) == nil)
    #expect(PublicPage.isEnabled(status: 404, content: [:]) == nil)
    #expect(PublicPage.isEnabled(status: 404, content: nil) == nil)
    #expect(PublicPage.isEnabled(status: 200, content: ["enabled": true]) == true)
    #expect(PublicPage.isEnabled(status: 200, content: [:]) == false)
    #expect(PublicPage.isEnabled(status: nil, content: nil) == nil)
    #expect(PublicPage.isEnabled(status: 429, content: [:]) == nil)
    #expect(PublicPage.isEnabled(status: 503, content: nil) == nil)
    #expect(PublicPage.isEnabled(status: 200, content: nil) == nil)
  }

  @Test func onlyAnOwnerWhoMaySendTheEventChangesThePage() {
    #expect(PublicPage.canChange(canInvite: true, powerLevel: 100, maySend: true))
    #expect(!PublicPage.canChange(canInvite: true, powerLevel: 50, maySend: true))
    #expect(!PublicPage.canChange(canInvite: true, powerLevel: 100, maySend: false))
  }

  @Test func withoutALinkThePageCanOnlyBeTurnedOff() {
    let on = PublicPage(isEnabled: true, canChange: true, link: nil)
    #expect(on.showsSwitch)
    #expect(on.sharedLink == nil)
    #expect(!on.isKnownNotPublic)
    #expect(!PublicPage(isEnabled: false, canChange: true, link: nil).isShown)
  }
}
