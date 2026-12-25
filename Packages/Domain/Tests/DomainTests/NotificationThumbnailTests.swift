import Foundation
import Testing

@testable import Domain

struct NotificationPictureSourceTests {
  private static let key = String(repeating: "A", count: 43)
  private static let iv = String(repeating: "A", count: 22)

  private static func file(_ mxc: String, version: String = "v2") -> [String: Any] {
    [
      "url": mxc, "v": version, "iv": iv, "hashes": ["sha256": key],
      "key": ["alg": "A256CTR", "k": key, "kty": "oct"],
    ]
  }

  private static func event(
    _ msgtype: String? = "m.image", type: String = "m.room.message", url: String? = nil,
    file: [String: Any]? = nil, thumbnail: String? = nil, thumbnailFile: [String: Any]? = nil
  ) throws -> String {
    var info: [String: Any] = ["thumbnail_info": ["mimetype": "image/png"]]
    info["thumbnail_url"] = thumbnail
    info["thumbnail_file"] = thumbnailFile
    var content: [String: Any] = ["info": info]
    content["msgtype"] = msgtype
    content["url"] = url
    content["file"] = file
    let data = try JSONSerialization.data(withJSONObject: ["type": type, "content": content])
    return String(decoding: data, as: UTF8.self)
  }

  private func choose(
    _ event: String, isEncrypted: Bool? = false, allowsEncrypted: Bool = false
  ) -> NotificationPictureSource? {
    NotificationPictureSource.choose(
      rawEvent: event, isRoomEncrypted: isEncrypted, allowsEncrypted: allowsEncrypted)
  }

  @Test func theSendersThumbnailComesBeforeTheContent() throws {
    let event = try Self.event(url: "mxc://hs/full", thumbnail: "mxc://hs/thumb")
    #expect(choose(event) == .serverThumbnail(server: "hs", mediaId: "thumb"))
  }

  @Test func theThumbnailFileComesBeforeTheThumbnailURL() throws {
    let event = try Self.event(
      thumbnail: "mxc://hs/other", thumbnailFile: Self.file("mxc://hs/thumb"))
    let source = try #require(choose(event, isEncrypted: true, allowsEncrypted: true))
    #expect(source.path == "media/download/hs/thumb")
    guard case .encrypted(_, _, let decryption, let mimeType) = source else {
      Issue.record("not encrypted")
      return
    }
    #expect(decryption.key == Data(count: 32))
    #expect(decryption.iv == Data(count: 16))
    #expect(mimeType == "image/png")
  }

  @Test func withoutAThumbnailTheServerScalesAnImage() throws {
    let source = choose(try Self.event(url: "mxc://hs/full"))
    #expect(
      source?.path == "media/thumbnail/hs/full?width=512&height=512&method=scale&animated=false")
  }

  @Test func aStickerUsesItsOwnAddress() throws {
    let event = try Self.event(nil, type: "m.sticker", url: "mxc://hs/sticker")
    #expect(choose(event) == .serverThumbnail(server: "hs", mediaId: "sticker"))
  }

  @Test func aVideoUsesOnlyItsThumbnail() throws {
    #expect(choose(try Self.event("m.video", url: "mxc://hs/film")) == nil)
    #expect(
      choose(try Self.event("m.video", url: "mxc://hs/film", thumbnail: "mxc://hs/still"))
        == .serverThumbnail(server: "hs", mediaId: "still"))
  }

  @Test(arguments: ["m.text", "m.file", "m.audio"])
  func otherMessagesHaveNoPicture(msgtype: String) throws {
    #expect(choose(try Self.event(msgtype, url: "mxc://hs/full")) == nil)
  }

  @Test(arguments: ["m.room.member", "org.matrix.msc4075.rtc.notification", "m.call.invite"])
  func invitationsAndCallsHaveNoPicture(type: String) throws {
    #expect(choose(try Self.event(nil, type: type, url: "mxc://hs/full")) == nil)
  }

  @Test(arguments: [true, nil] as [Bool?])
  func anEncryptedOrUnknownRoomHasNoPictureWhileTheSwitchIsOff(isEncrypted: Bool?) throws {
    #expect(!NotificationPictureSource.encryptedRoomPicturesEnabled)
    let event = try Self.event(
      file: Self.file("mxc://hs/full"), thumbnailFile: Self.file("mxc://hs/thumb"))
    #expect(
      NotificationPictureSource.choose(rawEvent: event, isRoomEncrypted: isEncrypted) == nil)
  }

  @Test func anEncryptedFileIsNotFetchedWhileTheSwitchIsOffEvenInAPlainRoom() throws {
    let event = try Self.event(thumbnailFile: Self.file("mxc://hs/thumb"))
    #expect(choose(event) == nil)
  }

  @Test func anEncryptedPictureWithoutAThumbnailIsNeverFetched() throws {
    let event = try Self.event(file: Self.file("mxc://hs/full"))
    #expect(choose(event, isEncrypted: true, allowsEncrypted: true) == nil)
  }

  @Test(arguments: [
    "mxc://hs", "mxc://hs/a/b", "mxc://hs/..", "mxc://../id", "mxc://h s/id", "mxc://hs/id?x=1",
    "https://other.example/picture",
  ])
  func aBadAddressIsNotFetched(address: String) throws {
    #expect(choose(try Self.event(url: address)) == nil)
  }

  @Test func anUnknownEncryptionVersionIsNotFetched() throws {
    let event = try Self.event(thumbnailFile: Self.file("mxc://hs/thumb", version: "v1"))
    #expect(choose(event, isEncrypted: true, allowsEncrypted: true) == nil)
  }
}

struct NotificationPicturePolicyTests {
  private func allows(
    _ previews: MediaPreviews?, isPrivate: Bool = true, ignored: [String]? = []
  ) -> Bool {
    NotificationPicturePolicy.allows(
      previews: previews, isPrivateRoom: isPrivate, senderId: "@a:hs", ignoredUsers: ignored)
  }

  @Test func theSettingDecides() {
    #expect(allows(.always, isPrivate: false))
    #expect(allows(.privateChats, isPrivate: true))
    #expect(!allows(.privateChats, isPrivate: false))
    #expect(!allows(.never))
  }

  @Test func anUnknownSettingOrBlockListShowsNothing() {
    #expect(!allows(nil))
    #expect(!allows(.always, ignored: nil))
  }

  @Test func aBlockedSenderShowsNothing() {
    #expect(!allows(.always, ignored: ["@a:hs"]))
  }

  @Test func theStricterOfTheTwoReadsWins() {
    #expect(NotificationPicturePolicy.previews(stored: .always, lastKnown: .never) == .never)
    #expect(
      NotificationPicturePolicy.previews(stored: .privateChats, lastKnown: .always)
        == .privateChats)
    #expect(NotificationPicturePolicy.previews(stored: nil, lastKnown: .always) == .always)
    #expect(NotificationPicturePolicy.previews(stored: nil, lastKnown: nil) == nil)
  }
}
