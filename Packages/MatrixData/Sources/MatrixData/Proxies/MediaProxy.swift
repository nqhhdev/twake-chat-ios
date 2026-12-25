import AppShared
import Domain
import Foundation
import ImageIO
import MatrixRustSDK
import UniformTypeIdentifiers

/// `MediaRepository` on the SDK client (ADR 0006): thumbnails and content come from the homeserver's media repository
/// and are decrypted by the SDK in encrypted rooms. Thumbnails are kept in memory for the session; nothing is written
/// to disk except a file the user opens, in a temporary folder. Nothing here logs.
public actor MediaProxy: MediaRepository {
  private let clientProvider: @Sendable () async -> Client?
  private let thumbnails = NSCache<NSString, NSData>()
  private let oversized = NSCache<NSString, NSNull>()
  private let memoryWarnings: MemoryWarnings
  private var cachedFiles: Set<String> = []

  static let cachedMediaLimit = 20 * 1024 * 1024

  private let files: @Sendable () async throws(MediaError) -> any MediaFiles
  private let accountId: @Sendable () async -> String?
  private let temporaryFiles: TemporaryFiles
  public nonisolated let outgoingDirectory: URL

  public init(
    authentication: MatrixAuthenticationRepository,
    temporaryFiles: TemporaryFiles = TemporaryFiles()
  ) {
    clientProvider = { await authentication.clientProxy?.client }
    accountId = {
      guard let proxy = await authentication.clientProxy else { return nil }
      return try? proxy.userId
    }
    files = { () async throws(MediaError) -> any MediaFiles in
      guard let client = await authentication.clientProxy?.client else { throw .notSignedIn }
      return SDKMediaFiles(client: client)
    }
    self.temporaryFiles = temporaryFiles
    outgoingDirectory = authentication.outgoingDirectory
    thumbnails.totalCostLimit = 64 * 1024 * 1024
    oversized.countLimit = Self.rememberedRefusals
    memoryWarnings = MemoryWarnings()
    Self.trim(thumbnails, on: memoryWarnings)
  }

  init(
    files: any MediaFiles, accountId: @escaping @Sendable () async -> String? = { nil },
    temporaryFiles: TemporaryFiles = TemporaryFiles(),
    outgoingDirectory: URL = OutgoingFiles.directory(for: "default"),
    notifications: NotificationCenter = .default
  ) {
    self.outgoingDirectory = outgoingDirectory
    clientProvider = { nil }
    self.accountId = accountId
    self.files = { () async throws(MediaError) -> any MediaFiles in files }
    self.temporaryFiles = temporaryFiles
    thumbnails.totalCostLimit = 64 * 1024 * 1024
    oversized.countLimit = Self.rememberedRefusals
    memoryWarnings = MemoryWarnings(notifications)
    Self.trim(thumbnails, on: memoryWarnings)
  }

  private static func trim(_ cache: NSCache<NSString, NSData>, on warnings: MemoryWarnings) {
    nonisolated(unsafe) let cache = cache
    warnings.follow { cache.removeAllObjects() }
  }

  static func cachesFile(ofSize size: Int?) -> Bool {
    guard let size else { return false }
    return size <= cachedMediaLimit
  }

  /// The largest thumbnail a homeserver keeps ready (Synapse's default sizes end at 800 by 600). A larger request
  /// made the server answer with a file of a megabyte or build a new picture, which took over a minute on staging.
  static let largestThumbnail = (width: 800, height: 600)
  /// Thumbnails loading at once. A screen of pictures asked for all of them together, and while they waited every
  /// other request of the app (sync, history, sending) timed out behind them.
  static let concurrentThumbnails = 2

  static let avatarSide = 192
  static let avatarFallbackLimit = 2 * 1024 * 1024
  static let rememberedRefusals = 512

  /// The size asked of the server: the wanted size, scaled down to fit `largestThumbnail` with its shape kept.
  static func serverSize(width: Int, height: Int) -> (width: Int, height: Int) {
    guard width > 0, height > 0 else { return largestThumbnail }
    if width == height, width <= avatarSide { return (avatarSide, avatarSide) }
    let largest = largestThumbnail
    let ratio = min(
      1, Double(largest.width) / Double(width), Double(largest.height) / Double(height))
    return (max(1, Int(Double(width) * ratio)), max(1, Int(Double(height) * ratio)))
  }

  private var loadingThumbnails = 0
  private var waitingThumbnails: [CheckedContinuation<Void, Never>] = []

  private func beginThumbnail() async {
    if loadingThumbnails < Self.concurrentThumbnails {
      loadingThumbnails += 1
      return
    }
    // The slot is handed over by `endThumbnail`, which leaves the count as it is.
    await withCheckedContinuation { waitingThumbnails.append($0) }
  }

  private func endThumbnail() {
    if waitingThumbnails.isEmpty {
      loadingThumbnails -= 1
    } else {
      waitingThumbnails.removeFirst().resume()
    }
  }

  public func thumbnail(_ media: MediaReference, width: Int, height: Int) async throws(MediaError)
    -> Data
  {
    let (width, height) = Self.serverSize(width: width, height: height)
    let key = "\(media.source)|\(width)x\(height)" as NSString
    if let cached = thumbnails.object(forKey: key) { return cached as Data }
    let files = try await self.files()
    await beginThumbnail()
    defer { endThumbnail() }
    if let cached = thumbnails.object(forKey: key) { return cached as Data }
    guard !Task.isCancelled, oversized.object(forKey: key) == nil else { throw .downloadFailed }
    do {
      let data: Data
      if let thumbnailSource = media.thumbnailSource {
        // The sender's own thumbnail: in an encrypted room the server cannot make one.
        data = try await files.getMediaContent(source: thumbnailSource)
      } else {
        data = try await files.getMediaThumbnail(
          source: media.source, width: width, height: height)
      }
      thumbnails.setObject(data as NSData, forKey: key, cost: data.count)
      return data
    } catch {
      guard media.mimeType?.hasPrefix("image/") == true else { throw .downloadFailed }
      let isAvatar = width == Self.avatarSide && height == Self.avatarSide
      let cap = isAvatar ? Self.avatarFallbackLimit : .max
      guard media.size ?? 0 <= cap else { throw .downloadFailed }
      let original = try await content(media)
      guard !Task.isCancelled else { throw .downloadFailed }
      guard original.count <= cap else {
        oversized.setObject(NSNull(), forKey: key)
        throw .downloadFailed
      }
      let limit = max(width, height)
      let data = await Task.detached(priority: .userInitiated) {
        MediaProxy.downsampledThumbnail(original, maxPixelSize: limit)
      }.value
      guard let data else { throw .downloadFailed }
      thumbnails.setObject(data as NSData, forKey: key, cost: data.count)
      return data
    }
  }

  nonisolated static func downsampledThumbnail(_ data: Data, maxPixelSize: Int) -> Data? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
      return nil
    }
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
    let encoded = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        encoded, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return encoded as Data
  }

  static func mediaSource(_ source: String) throws -> MediaSource {
    source.hasPrefix("mxc://")
      ? try MediaSource.fromUrl(url: source) : try MediaSource.fromJson(json: source)
  }

  public func maxUploadSize() async -> Int? {
    guard let client = await clientProvider(),
      let size = try? await client.getMaxMediaUploadSize(), size > 0
    else { return nil }
    return Int(clamping: size)
  }

  public func content(_ media: MediaReference) async throws(MediaError) -> Data {
    let files = try await self.files()
    do {
      return try await files.getMediaContent(source: media.source)
    } catch {
      throw .downloadFailed
    }
  }

  public func file(_ media: MediaReference, filename: String) async throws(MediaError)
    -> DownloadedMedia
  {
    let files = try await self.files()
    let name = Self.fileName(filename, mimeType: media.mimeType)
    let slot = await accountId() ?? "session"
    let folder = temporaryFiles.directory(for: slot).appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      throw .downloadFailed
    }
    do {
      let downloaded = try await files.getMediaFile(
        source: media.source, filename: name,
        mimeType: media.mimeType ?? "application/octet-stream",
        useCache: Self.cachesFile(ofSize: media.size),
        tempDir: folder.path(percentEncoded: false))
      if Self.cachesFile(ofSize: media.size) { cachedFiles.insert(media.source) }
      return DownloadedMedia(url: downloaded.url, retain: downloaded, cleanup: folder)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw .downloadFailed
    }
  }

  public func hasFile(_ media: MediaReference) async -> Bool {
    cachedFiles.contains(media.source)
  }

  /// The name a downloaded file gets: the last part of the one given, with the extension its MIME type calls for when
  /// it has none ("image" becomes "image.jpeg"), so Quick Look and the share sheet know it and offer Save Image.
  static func fileName(_ filename: String, mimeType: String?) -> String {
    let name = filename.isEmpty ? "file" : (filename as NSString).lastPathComponent
    guard (name as NSString).pathExtension.isEmpty,
      let ext = mimeType.flatMap({ UTType(mimeType: $0) })?.preferredFilenameExtension
    else { return name }
    return "\(name).\(ext)"
  }

  var queuedThumbnails: Int { waitingThumbnails.count }
}

protocol MediaFiles: Sendable {
  func getMediaContent(source: String) async throws -> Data
  func getMediaThumbnail(source: String, width: Int, height: Int) async throws -> Data
  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia
}

private struct SDKMediaFiles: MediaFiles {
  let client: Client

  func getMediaContent(source: String) async throws -> Data {
    try await client.getMediaContent(
      mediaSource: try MediaProxy.mediaSource(source), progressWatcher: nil)
  }

  func getMediaThumbnail(source: String, width: Int, height: Int) async throws -> Data {
    try await client.getMediaThumbnail(
      mediaSource: try MediaProxy.mediaSource(source), width: UInt64(width),
      height: UInt64(height))
  }

  func getMediaFile(
    source: String, filename: String?, mimeType: String, useCache: Bool, tempDir: String?
  ) async throws -> DownloadedMedia {
    let handle = try await client.getMediaFile(
      mediaSource: try MediaProxy.mediaSource(source), filename: filename, mimeType: mimeType,
      useCache: useCache, tempDir: tempDir, progressWatcher: nil)
    return DownloadedMedia(url: URL(fileURLWithPath: try handle.path()), retain: handle)
  }
}
