import Foundation
import Testing

@testable import Domain

struct NotificationPictureSourceTests {
  private static var file: [String: Any] { ["url": "mxc://hs/secret", "v": "v2"] }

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

  private func choose(_ event: String, isEncrypted: Bool? = false) -> NotificationPictureSource? {
    NotificationPictureSource.choose(rawEvent: event, isRoomEncrypted: isEncrypted)
  }

  private func source(_ mediaId: String) -> NotificationPictureSource {
    NotificationPictureSource(server: "hs", mediaId: mediaId)
  }

  @Test func theSendersThumbnailComesBeforeTheContent() throws {
    let event = try Self.event(url: "mxc://hs/full", thumbnail: "mxc://hs/thumb")
    #expect(choose(event) == source("thumb"))
  }

  @Test func withoutAThumbnailTheServerScalesAnImage() throws {
    let source = choose(try Self.event(url: "mxc://hs/full"))
    #expect(
      source?.path == "media/thumbnail/hs/full?width=512&height=512&method=scale&animated=false")
  }

  @Test func aStickerUsesItsOwnAddress() throws {
    let event = try Self.event(nil, type: "m.sticker", url: "mxc://hs/sticker")
    #expect(choose(event) == source("sticker"))
  }

  @Test func aVideoUsesOnlyItsThumbnail() throws {
    #expect(choose(try Self.event("m.video", url: "mxc://hs/film")) == nil)
    #expect(
      choose(try Self.event("m.video", url: "mxc://hs/film", thumbnail: "mxc://hs/still"))
        == source("still"))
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
  func anEncryptedOrUnknownRoomHasNoPicture(isEncrypted: Bool?) throws {
    let event = try Self.event(url: "mxc://hs/full", thumbnail: "mxc://hs/thumb")
    #expect(choose(event, isEncrypted: isEncrypted) == nil)
  }

  @Test func anEncryptedFileIsNotFetchedEvenInAPlainRoom() throws {
    #expect(choose(try Self.event(file: Self.file)) == nil)
    #expect(choose(try Self.event(url: "mxc://hs/full", thumbnailFile: Self.file)) == nil)
  }

  @Test(arguments: [
    "mxc://hs", "mxc://hs/a/b", "mxc://hs/..", "mxc://../id", "mxc://h s/id", "mxc://hs/id?x=1",
    "https://other.example/picture",
  ])
  func aBadAddressIsNotFetched(address: String) throws {
    #expect(choose(try Self.event(url: address)) == nil)
  }
}

private final class LimitClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private let fired: AsyncStream<Void>
  private let fire: AsyncStream<Void>.Continuation

  init() { (fired, fire) = AsyncStream<Void>.makeStream() }

  var now: Instant { Instant(offset: .zero) }
  var minimumResolution: Duration { .zero }

  func timeOut() { fire.yield() }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    for await _ in fired { return }
    throw CancellationError()
  }
}

private final class Asked: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var times: Int { lock.withLock { count } }
  func add() { lock.withLock { count += 1 } }
}

struct NotificationPictureLookupTests {
  private let candidate = NotificationPictureCandidate(
    source: NotificationPictureSource(server: "hs", mediaId: "id"), senderId: "@a:hs",
    isPrivateRoom: false)

  private func lookup(
    appLockIsOn: Bool? = false, previews: MediaPreviews? = .always, ignored: [String]? = [],
    asked: Asked = Asked()
  ) async -> NotificationPictureSource? {
    await NotificationPictureLookup.source(
      of: candidate, appLockIsOn: appLockIsOn, clock: LimitClock(), previews: { previews },
      ignoredUsers: {
        asked.add()
        return ignored
      })
  }

  @Test func anAllowedPictureIsFound() async {
    #expect(await lookup() == candidate.source)
  }

  @Test(arguments: [true, nil] as [Bool?])
  func withTheAppLockOnOrUnknownNothingIsAsked(appLockIsOn: Bool?) async {
    let asked = Asked()
    #expect(await lookup(appLockIsOn: appLockIsOn, asked: asked) == nil)
    #expect(asked.times == 0)
  }

  @Test(arguments: [MediaPreviews.never, .privateChats, nil])
  func aSettingThatHidesTheRoomAsksNothingOfTheServer(previews: MediaPreviews?) async {
    let asked = Asked()
    #expect(await lookup(previews: previews, asked: asked) == nil)
    #expect(asked.times == 0)
  }

  @Test func aBlockedSenderOrAnUnreadListShowsNothing() async {
    #expect(await lookup(ignored: ["@a:hs"]) == nil)
    #expect(await lookup(ignored: nil) == nil)
  }

  @Test func theStricterOfTheTwoReadsWins() {
    let previews = NotificationPictureLookup.previews
    #expect(previews(.always, .never) == .never)
    #expect(previews(.privateChats, .always) == .privateChats)
    #expect(previews(nil, .always) == .always)
    #expect(previews(nil, nil) == nil)
  }

  @Test func aLookupThatNeverAnswersStillDeliversTheFullTextAndEnds() async {
    let clock = LimitClock()
    let candidate = candidate
    let (never, silence) = AsyncStream<Void>.makeStream()
    var shown: [String] = []
    var attached = 0
    await NotificationPictureDelivery.run(
      show: { shown.append("Alice: photo") },
      picture: {
        #expect(shown == ["Alice: photo"])
        let source = await NotificationPictureLookup.source(
          of: candidate, appLockIsOn: false, clock: clock, previews: { .always },
          ignoredUsers: {
            clock.timeOut()
            await Task.detached { for await _ in never {} }.value
            return []
          })
        #expect(source == nil)
        return nil
      },
      attach: { _ in attached += 1 })
    #expect(shown == ["Alice: photo"])
    #expect(attached == 0)
    silence.finish()
  }
}
