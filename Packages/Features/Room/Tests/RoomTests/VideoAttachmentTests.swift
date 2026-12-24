import AVFoundation
import CoreVideo
import Domain
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import Room

struct VideoAttachmentTests {
  private let account = OutgoingFiles.directory(for: "video-\(UUID().uuidString)")

  @Test func aMovieIsKeptAsAFile() {
    #expect(AttachmentLoader.keepsVideoAsFile([.mpeg4Movie]))
    #expect(AttachmentLoader.keepsVideoAsFile([.quickTimeMovie]))
    #expect(AttachmentLoader.keepsVideoAsFile([.video]))
    #expect(AttachmentLoader.keepsVideoAsFile([.quickTimeMovie, .jpeg]))
    #expect(!AttachmentLoader.keepsVideoAsFile([.jpeg]))
    #expect(!AttachmentLoader.keepsVideoAsFile([.jpeg, .mpeg4Movie]))
    #expect(!AttachmentLoader.keepsVideoAsFile([]))
  }

  @Test func aLargeVideoStaysFileBackedAndIsNotLoadedAsData() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
    FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: 256 * 1024 * 1024)
    try handle.close()
    defer { try? FileManager.default.removeItem(at: url) }

    let reads = LoadReads()
    let loaded = await AttachmentLoader.load(
      types: [.quickTimeMovie, .jpeg],
      in: account,
      movieFile: { url },
      imageFile: {
        reads.data()
        return nil
      })
    let video = try #require(loaded)
    #expect(reads.dataCount == 0)
    #expect(video.fileURL.path.hasPrefix(account.path))
    #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    #expect(video.size == 256 * 1024 * 1024)
    guard case .video = video.kind else {
      Issue.record("A picked video stays a video")
      return
    }
    let values = try video.fileURL.resourceValues(
      forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
    #expect(values.fileSize == 256 * 1024 * 1024)
    #expect((values.totalFileAllocatedSize ?? 0) < 1024 * 1024)
  }

  @Test func aVideoFileThatCannotBeReadIsNotReplacedByADataLoad() async {
    let reads = LoadReads()
    let loaded = await AttachmentLoader.load(
      types: [.mpeg4Movie],
      in: account,
      movieFile: { nil },
      imageFile: {
        reads.data()
        return nil
      })
    #expect(loaded == nil)
    #expect(reads.dataCount == 0)
  }

  @Test func aPickedPictureStaysAFileUnderItsOwnName() async throws {
    let reads = LoadReads()
    let folder = try OutgoingFiles.newFolder(
      in: OutgoingFiles.directory(for: AttachmentLoader.stagingName))
    let file = folder.appending(path: "IMG_0001.jpeg")
    try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: file)
    let loaded = await AttachmentLoader.load(
      types: [.jpeg, .mpeg4Movie],
      in: account,
      movieFile: {
        reads.movie()
        return nil
      },
      imageFile: { file })
    let picture = try #require(loaded)
    defer { AttachmentLoader.remove(picture) }
    #expect(reads.movieCount == 0)
    #expect(picture.fileURL.path.hasPrefix(account.path))
    #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    #expect(picture.fileURL.lastPathComponent != "IMG_0001.jpeg")
    #expect(picture.size == 4)
    #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    guard case .image = picture.kind else {
      Issue.record("A picture listed first stays a picture")
      return
    }
  }

  @Test func theComposerPreviewScalesAVideoFrameInsteadOfDecodingItWhole() async throws {
    let url = try await movie(width: 960, height: 540)
    defer { try? FileManager.default.removeItem(at: url) }
    let loaded = AttachmentLoader.video(at: url)
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let natural = try await track.load(.naturalSize)
    #expect(max(abs(natural.width), abs(natural.height)) > AttachmentLoader.videoPreviewMaxSide)
    let image = try #require(await loaded.previewImage())
    let pixels = try #require(image.cgImage)
    #expect(max(pixels.width, pixels.height) <= Int(AttachmentLoader.videoPreviewMaxSide))
    #expect(pixels.width > 0)
    #expect(pixels.height > 0)
    let values = try url.resourceValues(forKeys: [.fileSizeKey])
    #expect(loaded.size == values.fileSize)
    #expect(loaded.fileURL == url)
  }

  private func movie(width: Int, height: Int) async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
      ])
    let box = MovieWriter(
      writer: writer, input: input, adaptor: adaptor, width: width, height: height)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? URLError(.cannotCreateFile) }
    writer.startSession(atSourceTime: .zero)
    let wrote = await withCheckedContinuation { continuation in
      input.requestMediaDataWhenReady(on: DispatchQueue(label: "room.video-fixture")) {
        box.appendOnce(continuation)
      }
    }
    guard wrote else {
      try? FileManager.default.removeItem(at: url)
      throw URLError(.cannotCreateFile)
    }
    return url
  }
}

private final class LoadReads: @unchecked Sendable {
  private let lock = NSLock()
  private var dataLoads = 0
  private var movieLoads = 0

  func data() {
    lock.lock()
    dataLoads += 1
    lock.unlock()
  }

  func movie() {
    lock.lock()
    movieLoads += 1
    lock.unlock()
  }

  var dataCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return dataLoads
  }

  var movieCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return movieLoads
  }
}

private final class MovieWriter: @unchecked Sendable {
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  let adaptor: AVAssetWriterInputPixelBufferAdaptor
  let width: Int
  let height: Int
  private let lock = NSLock()
  private var started = false

  init(
    writer: AVAssetWriter, input: AVAssetWriterInput,
    adaptor: AVAssetWriterInputPixelBufferAdaptor, width: Int, height: Int
  ) {
    self.writer = writer
    self.input = input
    self.adaptor = adaptor
    self.width = width
    self.height = height
  }

  func appendOnce(_ continuation: CheckedContinuation<Bool, Never>) {
    guard input.isReadyForMoreMediaData else { return }
    lock.lock()
    if started {
      lock.unlock()
      return
    }
    started = true
    lock.unlock()
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
      kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    guard let buffer else {
      input.markAsFinished()
      writer.cancelWriting()
      continuation.resume(returning: false)
      return
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    if let base = CVPixelBufferGetBaseAddress(buffer) {
      memset(base, 0x40, CVPixelBufferGetDataSize(buffer))
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    let appended = adaptor.append(buffer, withPresentationTime: .zero)
    input.markAsFinished()
    guard appended else {
      writer.cancelWriting()
      continuation.resume(returning: false)
      return
    }
    writer.finishWriting { continuation.resume(returning: self.writer.status == .completed) }
  }
}
