import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  func sendAlbumItem(
    _ attachment: OutgoingAttachment, batchId: String, progress: @escaping UploadProgress
  ) async throws(TimelineError) {
    let opened = try openedState()
    let client = opened.client.client
    let url = attachment.fileURL
    guard FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else {
      throw .uploadFailed
    }
    let isEncrypted = (try? await opened.room.latestEncryptionState()) != .notEncrypted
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
      let media = try await Self.upload(
        url, mimeType: mimeType, encrypted: isEncrypted, client: client, progress: progress)
      var thumbnailMedia: AlbumItemContent.Media?
      var thumbnailInfo: [String: Any]?
      if let thumbnail {
        thumbnailMedia = try await Self.upload(
          thumbnail.url, mimeType: "image/jpeg", encrypted: isEncrypted, client: client,
          progress: nil)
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
      _ = try await opened.room.sendRaw(
        eventType: "m.room.message", content: String(decoding: json, as: UTF8.self))
    } catch {
      throw Self.failure("sendAlbumItem", error)
    }
  }

  private static func upload(
    _ file: URL, mimeType: String, encrypted: Bool, client: Client, progress: UploadProgress?
  ) async throws -> AlbumItemContent.Media {
    let watcher = progress.map(UploadProgressWatcher.init)
    guard encrypted else {
      let data = try Data(contentsOf: file, options: .mappedIfSafe)
      return .url(
        try await client.uploadMedia(mimeType: mimeType, data: data, progressWatcher: watcher))
    }
    return try await withSealedCopy(of: file) { sealed, data in
      let url = try await client.uploadMedia(
        mimeType: "application/octet-stream", data: data, progressWatcher: watcher)
      return .file(sealed.file(url: url))
    }
  }

  static func withSealedCopy<T>(
    of file: URL, _ use: (AttachmentCrypto.EncryptedFile, Data) async throws -> T
  ) async throws -> T {
    let sealedURL = file.deletingLastPathComponent().appending(
      path: "sealed-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: sealedURL) }
    let sealed = try AttachmentCrypto.encrypt(file: file, to: sealedURL)
    return try await use(sealed, try Data(contentsOf: sealedURL, options: .mappedIfSafe))
  }
}

private final class UploadProgressWatcher: ProgressWatcher {
  private let report: UploadProgress

  init(report: @escaping UploadProgress) {
    self.report = report
  }

  func transmissionProgress(progress: TransmissionProgress) {
    guard progress.total > 0 else { return }
    report(min(1, Double(progress.current) / Double(progress.total)))
  }
}
