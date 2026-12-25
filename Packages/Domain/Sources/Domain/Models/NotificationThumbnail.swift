import Foundation

public struct NotificationThumbnail: Sendable, Equatable {
  public struct Decryption: Sendable, Equatable {
    public let key: Data
    public let iv: Data
    public let sha256: Data

    public init(key: Data, iv: Data, sha256: Data) {
      self.key = key
      self.iv = iv
      self.sha256 = sha256
    }
  }

  public let request: URLRequest
  public let decryption: Decryption?
  public let mimeType: String?

  public init(request: URLRequest, decryption: Decryption? = nil, mimeType: String? = nil) {
    self.request = request
    self.decryption = decryption
    self.mimeType = mimeType
  }
}

public enum NotificationPictureSource: Sendable, Equatable {
  case serverThumbnail(server: String, mediaId: String)
  case encrypted(
    server: String, mediaId: String, decryption: NotificationThumbnail.Decryption,
    mimeType: String?)

  public static let encryptedRoomPicturesEnabled = false

  public static let thumbnailSide = 512

  public static func choose(
    rawEvent: String, isRoomEncrypted: Bool?, allowsEncrypted: Bool = encryptedRoomPicturesEnabled
  ) -> NotificationPictureSource? {
    let isPlainRoom = isRoomEncrypted == false
    guard isPlainRoom || allowsEncrypted,
      let event = try? JSONSerialization.jsonObject(with: Data(rawEvent.utf8)) as? [String: Any],
      let content = event["content"] as? [String: Any],
      let kind = kind(type: event["type"] as? String, msgtype: content["msgtype"] as? String)
    else { return nil }
    let info = content["info"] as? [String: Any]
    if let file = info?["thumbnail_file"] as? [String: Any] {
      let thumbnailInfo = info?["thumbnail_info"] as? [String: Any]
      if allowsEncrypted, let found = encrypted(file) {
        return .encrypted(
          server: found.address.server, mediaId: found.address.mediaId,
          decryption: found.decryption,
          mimeType: thumbnailInfo?["mimetype"] as? String ?? "image/jpeg")
      }
      return nil
    }
    if let thumbnail = address(info?["thumbnail_url"]) {
      return .serverThumbnail(server: thumbnail.server, mediaId: thumbnail.mediaId)
    }
    guard kind != .video, isPlainRoom, content["file"] == nil, let full = address(content["url"])
    else { return nil }
    return .serverThumbnail(server: full.server, mediaId: full.mediaId)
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

  public var path: String {
    switch self {
    case .serverThumbnail(let server, let mediaId):
      "media/thumbnail/\(server)/\(mediaId)?width=\(Self.thumbnailSide)"
        + "&height=\(Self.thumbnailSide)&method=scale&animated=false"
    case .encrypted(let server, let mediaId, _, _):
      "media/download/\(server)/\(mediaId)"
    }
  }

  private static func address(_ value: Any?) -> (server: String, mediaId: String)? {
    guard let text = value as? String, text.hasPrefix("mxc://") else { return nil }
    let parts = text.dropFirst("mxc://".count).split(
      separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, let server = segment(parts[0], allowing: "-._:[]"),
      let mediaId = segment(parts[1], allowing: "-_")
    else { return nil }
    return (server, mediaId)
  }

  private static func segment(_ text: Substring, allowing punctuation: String) -> String? {
    guard !text.isEmpty, text != ".", text != "..",
      text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || punctuation.contains($0)) })
    else { return nil }
    return text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
  }

  private static func encrypted(_ file: [String: Any]) -> (
    address: (server: String, mediaId: String), decryption: NotificationThumbnail.Decryption
  )? {
    guard let address = address(file["url"]), file["v"] as? String == "v2",
      let jwk = file["key"] as? [String: Any], jwk["alg"] as? String == "A256CTR",
      let key = base64(jwk["k"]), key.count == 32,
      let iv = base64(file["iv"]), iv.count == 16,
      let hashes = file["hashes"] as? [String: Any],
      let sha256 = base64(hashes["sha256"]), sha256.count == 32
    else { return nil }
    return (address, NotificationThumbnail.Decryption(key: key, iv: iv, sha256: sha256))
  }

  private static func base64(_ value: Any?) -> Data? {
    guard var text = value as? String else { return nil }
    text = text.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    while text.count % 4 != 0 { text += "=" }
    return Data(base64Encoded: text)
  }
}

public enum NotificationPicturePolicy {
  public static func previews(stored: MediaPreviews?, lastKnown: MediaPreviews?) -> MediaPreviews? {
    let known = [stored, lastKnown].compactMap { $0 }
    if known.contains(.never) { return .never }
    if known.contains(.privateChats) { return .privateChats }
    return known.first
  }

  public static func allows(
    previews: MediaPreviews?, isPrivateRoom: Bool, senderId: String, ignoredUsers: [String]?
  ) -> Bool {
    guard let previews, let ignoredUsers, !ignoredUsers.contains(senderId) else { return false }
    return previews.showsMedia(inPrivateRoom: isPrivateRoom)
  }
}
