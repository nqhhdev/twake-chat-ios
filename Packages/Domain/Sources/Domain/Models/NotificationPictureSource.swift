import Foundation

public struct NotificationPictureSource: Sendable, Equatable {
  public static let thumbnailSide = 512

  public let server: String
  public let mediaId: String

  public init(server: String, mediaId: String) {
    self.server = server
    self.mediaId = mediaId
  }

  public var path: String {
    "media/thumbnail/\(server)/\(mediaId)?width=\(Self.thumbnailSide)"
      + "&height=\(Self.thumbnailSide)&method=scale&animated=false"
  }

  public static func choose(rawEvent: String, isRoomEncrypted: Bool?) -> NotificationPictureSource?
  {
    guard isRoomEncrypted == false,
      let event = try? JSONSerialization.jsonObject(with: Data(rawEvent.utf8)) as? [String: Any],
      let content = event["content"] as? [String: Any],
      let kind = kind(type: event["type"] as? String, msgtype: content["msgtype"] as? String)
    else { return nil }
    let info = content["info"] as? [String: Any]
    guard info?["thumbnail_file"] == nil else { return nil }
    if let thumbnail = address(info?["thumbnail_url"]) { return thumbnail }
    guard kind != .video, content["file"] == nil else { return nil }
    return address(content["url"])
  }

  private enum Kind {
    case image, sticker, video
  }

  private static func kind(type: String?, msgtype: String?) -> Kind? {
    switch (type, msgtype) {
    case ("m.sticker", _): .sticker
    case ("m.room.message", "m.image"): .image
    case ("m.room.message", "m.video"): .video
    default: nil
    }
  }

  private static func address(_ value: Any?) -> NotificationPictureSource? {
    guard let text = value as? String, text.hasPrefix("mxc://") else { return nil }
    let parts = text.dropFirst("mxc://".count).split(
      separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, let server = segment(parts[0], allowing: "-._:[]"),
      let mediaId = segment(parts[1], allowing: "-_")
    else { return nil }
    return NotificationPictureSource(server: server, mediaId: mediaId)
  }

  private static func segment(_ text: Substring, allowing punctuation: String) -> String? {
    guard !text.isEmpty, text != ".", text != "..",
      text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || punctuation.contains($0)) })
    else { return nil }
    return text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
  }
}

public struct NotificationPictureCandidate: Sendable, Equatable {
  public let source: NotificationPictureSource
  public let senderId: String
  public let isPrivateRoom: Bool

  public init(source: NotificationPictureSource, senderId: String, isPrivateRoom: Bool) {
    self.source = source
    self.senderId = senderId
    self.isPrivateRoom = isPrivateRoom
  }
}

public enum NotificationPictureLookup {
  public static let limit: Duration = .seconds(3)

  public static func previews(stored: MediaPreviews?, lastKnown: MediaPreviews?) -> MediaPreviews? {
    let known = [stored, lastKnown].compactMap { $0 }
    if known.contains(.never) { return .never }
    if known.contains(.privateChats) { return .privateChats }
    return known.first
  }

  public static func source<C: Clock>(
    of candidate: NotificationPictureCandidate?, appLockIsOn: Bool?, clock: C = ContinuousClock(),
    previews: @escaping @Sendable () async -> MediaPreviews?,
    ignoredUsers: @escaping @Sendable () async -> [String]?
  ) async -> NotificationPictureSource? where C.Duration == Duration {
    guard appLockIsOn == false, let candidate else { return nil }
    return await within(limit, clock: clock) {
      guard await previews()?.showsMedia(inPrivateRoom: candidate.isPrivateRoom) == true,
        let ignored = await ignoredUsers(), !ignored.contains(candidate.senderId)
      else { return nil }
      return candidate.source
    }
  }

  private static func within<Value: Sendable, C: Clock>(
    _ limit: Duration, clock: C, _ work: @escaping @Sendable () async -> Value?
  ) async -> Value? where C.Duration == Duration {
    let (answers, answer) = AsyncStream<Value?>.makeStream()
    let lookup = Task { _ = answer.yield(await work()) }
    let timer = Task {
      try? await clock.sleep(for: limit)
      if !Task.isCancelled { answer.yield(nil) }
    }
    defer {
      lookup.cancel()
      timer.cancel()
    }
    for await value in answers { return value }
    return nil
  }
}

public enum NotificationPictureDelivery {
  public static func run(
    show: () async -> Void, picture: () async -> URLRequest?, attach: (URLRequest) async -> Void
  ) async {
    await show()
    if let request = await picture() { await attach(request) }
  }
}
