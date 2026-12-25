import AppShared
import Foundation
import Testing

struct StoredSessionOAuthDataTests {
  private let oauthData = #"{"client_id":"oauth-client"}"#

  private func session(oauthData: String?) -> StoredSession {
    StoredSession(
      userId: "@alice:example.org", deviceId: "DEVICE",
      homeserverURL: URL(string: "https://matrix.example.org")!,
      accessToken: "access-secret", refreshToken: "refresh-secret", oauthData: oauthData)
  }

  @Test func oauthDataRoundTrips() throws {
    let value = session(oauthData: oauthData)
    let decoded = try JSONDecoder().decode(StoredSession.self, from: JSONEncoder().encode(value))
    #expect(decoded == value)
    #expect(decoded.oauthData == oauthData)
  }

  @Test func recordSavedBeforeTheFieldExistedDecodesWithoutIt() throws {
    let json = Data(
      """
      {"userId":"@alice:example.org","deviceId":"DEVICE","homeserverURL":"https:\\/\\/matrix.example.org",\
      "accessToken":"access-secret","refreshToken":"refresh-secret"}
      """.utf8)
    let decoded = try JSONDecoder().decode(StoredSession.self, from: json)
    #expect(decoded.oauthData == nil)
    #expect(decoded == session(oauthData: nil))
  }

  @Test func aSessionWithoutOAuthIsSavedAsBefore() throws {
    let data = try JSONEncoder().encode(session(oauthData: nil))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["oauthData"] == nil)
  }

  @Test func anOlderRecordShapeIgnoresTheField() throws {
    struct OlderRecord: Decodable {
      let userId: String
      let accessToken: String
    }
    let data = try JSONEncoder().encode(session(oauthData: oauthData))
    let older = try JSONDecoder().decode(OlderRecord.self, from: data)
    #expect(older.userId == "@alice:example.org")
    #expect(older.accessToken == "access-secret")
  }

  @Test func descriptionsHideTheOAuthData() {
    let value = session(oauthData: oauthData)
    #expect(!String(describing: value).contains("oauth-client"))
    #expect(!String(reflecting: value).contains("oauth-client"))
  }
}
