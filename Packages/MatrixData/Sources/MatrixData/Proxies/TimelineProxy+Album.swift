import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  func sendAlbumItem(
    _ attachment: OutgoingAttachment, batchId: String, progress: @escaping UploadProgress
  ) async throws(TimelineError) {
    let opened = try openedState()
    let gate = opened.client.uploads
    let uploader = Self.uploader(for: opened.client.client, gate: gate)
    let room = opened.room
    let url = attachment.fileURL
    guard FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else {
      throw .uploadFailed
    }
    let mimeType = Self.mimeType(for: attachment)
    var isVideo = false
    var visual: AttachmentMetadata.Visual
    var thumbnail: AttachmentMetadata.Thumbnail?
    switch attachment.kind {
    case .video(let width, let height, let duration):
      isVideo = true
      visual = await AttachmentMetadata.video(
        at: url, width: width, height: height, duration: duration)
      thumbnail = await AttachmentMetadata.videoThumbnail(at: url)
    case .image(let width, let height):
      visual = AttachmentMetadata.image(at: url, width: width, height: height)
      thumbnail = AttachmentMetadata.imageThumbnail(at: url)
    default:
      throw .unsupportedType
    }
    defer { if let thumbnail { try? FileManager.default.removeItem(at: thumbnail.url) } }
    do {
      let (media, thumbnailMedia) = try await Self.uploadedForRoom(
        isEncrypted: { (try? await room.latestEncryptionState()) != .notEncrypted },
        upload: { encrypted in
          let media = try await Self.upload(
            url, mimeType: mimeType, encrypted: encrypted, uploader: uploader, progress: progress)
          var thumbnailMedia: AlbumItemContent.Media?
          if let thumbnail {
            thumbnailMedia = try await Self.upload(
              thumbnail.url, mimeType: "image/jpeg", encrypted: encrypted, uploader: uploader,
              progress: nil)
          }
          return (media, thumbnailMedia)
        })
      var thumbnailInfo: [String: Any]?
      if let thumbnail {
        thumbnailInfo = [
          "mimetype": "image/jpeg", "size": thumbnail.size, "w": thumbnail.width,
          "h": thumbnail.height,
        ]
      }
      let item = AlbumItemContent.Item(
        isVideo: isVideo, filename: url.lastPathComponent, caption: attachment.caption,
        mimeType: mimeType, size: AttachmentMetadata.size(of: url, given: attachment.size),
        width: visual.width, height: visual.height, blurhash: visual.blurhash,
        duration: isVideo ? visual.duration : nil, media: media, thumbnail: thumbnailMedia,
        thumbnailInfo: thumbnailInfo)
      let content = AlbumItemContent.content(
        item, batchId: batchId, replyTo: attachment.replyTo, threadRoot: threadRoot)
      let json = try JSONSerialization.data(withJSONObject: content)
      try gate.check()
      _ = try await room.sendRaw(
        eventType: "m.room.message", content: String(decoding: json, as: UTF8.self))
    } catch {
      throw Self.failure("sendAlbumItem", error)
    }
  }

  static func uploadedForRoom<T>(
    isolation: isolated (any Actor)? = #isolation, isEncrypted: () async -> Bool,
    upload: (Bool) async throws -> T
  ) async throws -> T {
    let wasEncrypted = await isEncrypted()
    let uploaded = try await upload(wasEncrypted)
    guard !wasEncrypted, await isEncrypted() else { return uploaded }
    return try await upload(true)
  }

  static func upload(
    _ file: URL, mimeType: String, encrypted: Bool, uploader: MediaUpload, progress: UploadProgress?
  ) async throws -> AlbumItemContent.Media {
    guard encrypted else {
      return .url(try await uploader.upload(file, mimeType: mimeType, progress: progress))
    }
    return try await withSealedCopy(of: file) { sealed, sealedFile in
      let url = try await uploader.upload(
        sealedFile, mimeType: "application/octet-stream", progress: progress)
      return .file(sealed.file(url: url))
    }
  }

  static func withSealedCopy<T>(
    of file: URL, _ use: (AttachmentCrypto.EncryptedFile, URL) async throws -> T
  ) async throws -> T {
    let sealedURL = file.deletingLastPathComponent().appending(
      path: "sealed-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: sealedURL) }
    let sealed = try AttachmentCrypto.encrypt(file: file, to: sealedURL)
    return try await use(sealed, sealedURL)
  }

  private static func uploader(for client: Client, gate: UploadGate) -> MediaUpload {
    MediaUpload(
      account: {
        let session = try client.session()
        return MediaUpload.Account(
          homeserver: session.homeserverUrl, accessToken: session.accessToken)
      },
      renew: {
        guard let userId = try? client.userId() else { return }
        _ = try? await client.searchUsers(searchTerm: userId, limit: 1)
      }, gate: gate)
  }
}
