import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TestMedia {
  static let place = "Zzyzxville"
  static let coordinates = "+01.5000+002.5000/"

  static var png: Data {
    let header = big(8) + big(4) + Data([8, 0, 0, 0, 0])
    let rows = (Data(count: 36) as NSData)
    let packed = (try? rows.compressed(using: .zlib) as Data) ?? Data()
    let pixels = Data([0x78, 0x9C]) + packed + big(0x0024_0001)
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + pngChunk("IHDR", header)
      + pngChunk("IDAT", pixels) + pngChunk("IEND", Data())
  }
  static var gif: Data { (try? picture(.gif)) ?? Data() }

  private static var marker: Data { Data(place.utf8) }

  static var xmp: Data {
    Data(
      """
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF \
      xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
      xmlns:exif="http://ns.adobe.com/exif/1.0/" exif:Latitude="\(place)"/></rdf:RDF></x:xmpmeta>
      """.utf8)
  }

  static func folder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "media-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  static func file(_ data: Data, named name: String) throws -> URL {
    let url = try folder().appending(path: name)
    try data.write(to: url)
    return url
  }

  static func picture(
    _ type: UTType, width: Int = 8, height: Int = 4, located: Bool = false, orientation: Int = 1,
    frames: Int = 1
  ) throws -> Data {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { throw CocoaError(.featureUnsupported) }
    context.setFillColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    let output = NSMutableData()
    guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithData(
        output, type.identifier as CFString, frames, nil)
    else { throw CocoaError(.featureUnsupported) }
    var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
    if located {
      properties[kCGImagePropertyGPSDictionary] = [
        kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N",
      ]
      properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCity: place]
      properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: place]
      properties[kCGImagePropertyTIFFDictionary] = [
        kCGImagePropertyTIFFImageDescription: place, kCGImagePropertyTIFFModel: place,
      ]
      properties[kCGImageDestinationEmbedThumbnail] = true
    }
    for _ in 0..<frames {
      CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }

  static func markedJpeg(orientation: Int = 6) throws -> Data {
    var data = try picture(.jpeg, located: true, orientation: orientation)
    let segments: [(UInt8, String)] = [
      (0xE0, "JFXX\0"), (0xE1, "Exif\0\0"), (0xE1, "http://ns.adobe.com/xap/1.0/\0"),
      (0xE1, "http://ns.adobe.com/xmp/extension/\0"), (0xE2, "MPF\0"), (0xE2, "unknown\0"),
      (0xE7, "unknown\0"), (0xEB, "JP c2pa\0"), (0xED, "Photoshop 3.0\0"), (0xFE, ""),
    ]
    var position = 2
    while position + 4 <= data.count, data[position + 1] != 0xDB {
      position += 2 + number(data, position + 2, 2)
    }
    for (kind, header) in segments {
      let payload = Data(header.utf8) + xmp + marker
      let length = payload.count + 2
      data.insert(
        contentsOf: [0xFF, kind, UInt8(length >> 8), UInt8(length & 0xFF)] + payload, at: position)
      position += length + 2
    }
    return data + Data("....ftypmp42 motion ".utf8) + marker
  }

  static func markedPng() throws -> Data {
    var data = try picture(.png, located: true, orientation: 6)
    var chunks = pngChunk("tEXt", Data("Comment\0".utf8) + marker)
    chunks += pngChunk("iTXt", Data("XML:com.adobe.xmp\0\0\0\0\0".utf8) + xmp)
    let packed = try (marker as NSData).compressed(using: .zlib) as Data
    chunks += pngChunk("zTXt", Data("Location\0\0".utf8) + packed)
    chunks += pngChunk("eXIf", marker)
    chunks += pngChunk("prVt", marker)
    chunks += pngChunk("tIME", marker)
    data.insert(contentsOf: chunks, at: data.count - 12)
    return data + marker
  }

  static func markedGif(frames: Int = 3) throws -> Data {
    var data = try picture(.gif, frames: frames)
    let text = Data([UInt8(marker.count)]) + marker + Data([0])
    var blocks = Data([0x21, 0xFE]) + text
    blocks += Data([0x21, 0x01]) + text
    blocks += Data([0x21, 0xFF, 0x0B]) + Data("XMP DataXMP".utf8) + text
    blocks += Data([0x21, 0xFF, 0x0B]) + Data("UNKNOWNAPP1".utf8) + text
    blocks += Data([0x21, 0x99]) + text
    data.insert(contentsOf: blocks, at: data.count - 1)
    return data + marker
  }

  static func markedTiff() throws -> Data {
    try picture(.tiff, located: true, orientation: 6) + marker
  }

  static func markedWebP(animated: Bool) throws -> Data {
    let pixel = Data([
      0x2F, 0, 0, 0, 0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xFE, 0x07,
    ])
    var chunks = riffChunk("VP8X", Data([animated ? 0x0E : 0x0C, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
    if animated {
      chunks += riffChunk("ANIM", Data(count: 6))
      let header = Data(count: 12) + Data([100, 0, 0, 0])
      let frame = header + riffChunk("VP8L", pixel) + riffChunk("junk", marker)
      chunks += riffChunk("ANMF", frame) + riffChunk("ANMF", frame)
    } else {
      chunks += riffChunk("VP8L", pixel)
    }
    chunks += riffChunk("EXIF", marker) + riffChunk("XMP ", xmp) + riffChunk("junk", marker)
    return Data("RIFF".utf8) + little(chunks.count + 4) + Data("WEBP".utf8) + chunks + marker
  }

  private static func little(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
  }

  private static func big(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
  }

  private static func riffChunk(_ type: String, _ body: Data) -> Data {
    Data(type.utf8) + little(body.count) + body + Data(count: body.count % 2)
  }

  private static func pngChunk(_ type: String, _ body: Data) -> Data {
    var checksum: UInt32 = 0xFFFF_FFFF
    for byte in Data(type.utf8) + body {
      checksum ^= UInt32(byte)
      for _ in 0..<8 { checksum = (checksum >> 1) ^ (0xEDB8_8320 & (0 &- (checksum & 1))) }
    }
    return big(body.count) + Data(type.utf8) + body + big(Int(~checksum))
  }

  static func noisePicture(
    _ type: UTType, width: Int, height: Int, located: Bool = false, orientation: Int = 1,
    isHalfClear: Bool = false
  ) throws -> Data {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
    if isHalfClear {
      for row in 0..<height {
        let start = row * width * 4
        let middle = start + width * 2
        bytes.replaceSubrange(start..<middle, with: repeatElement(0, count: width * 2))
        for alpha in stride(from: middle + 3, to: start + width * 4, by: 4) { bytes[alpha] = 255 }
      }
    }
    let output = NSMutableData()
    guard
      let provider = CGDataProvider(data: Data(bytes) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(
          rawValue: (isHalfClear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let destination = CGImageDestinationCreateWithData(
        output, type.identifier as CFString, 1, nil)
    else { throw CocoaError(.featureUnsupported) }
    var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
    if located {
      properties[kCGImagePropertyGPSDictionary] = [
        kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N",
      ]
      properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifUserComment: place]
    }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }

  static func checkerboard(width: Int, height: Int) throws -> Data {
    let pixels = (0..<width * height).map { UInt8(($0 % width + $0 / width) % 2 * 255) }
    let output = NSMutableData()
    guard
      let provider = CGDataProvider(data: Data(pixels) as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(), provider: provider,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let destination = CGImageDestinationCreateWithData(
        output, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.featureUnsupported) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }

  static func video(
    _ type: AVFileType, marked: Bool, handler: String? = nil,
    width: Int = 64, height: Int = 32, frames: Int = 4
  ) async throws -> URL {
    let isNoisy = width > 64
    let url = try folder().appending(path: type == .mov ? "clip.mov" : "clip.mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: type)
    let video = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: isNoisy
          ? [AVVideoMaxKeyFrameIntervalKey: 1, AVVideoAverageBitRateKey: 80_000_000]
          : [String: Any](),
      ])
    video.transform = CGAffineTransform(
      a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
    let audio = AVAssetWriterInput(
      mediaType: .audio,
      outputSettings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
      ])
    let pixels = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video, sourcePixelBufferAttributes: nil)
    writer.add(video)
    writer.add(audio)
    if marked {
      writer.metadata = [
        item(.quickTimeMetadataLocationISO6709), item(.commonIdentifierDescription),
      ]
    }
    let timed = marked ? try timedInput() : nil
    if let timed { writer.add(timed.assetWriterInput) }
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32ARGB, nil, &buffer)
    guard let buffer else { throw CocoaError(.fileWriteUnknown) }
    if isNoisy { fillWithNoise(buffer) }
    for frame in 0..<frames {
      try await waitUntilReady(video, of: writer)
      pixels.append(
        buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(frames)))
    }
    video.markAsFinished()
    try await waitUntilReady(audio, of: writer)
    audio.append(try silence())
    audio.markAsFinished()
    if let timed {
      try await waitUntilReady(timed.assetWriterInput, of: writer)
      timed.append(
        AVTimedMetadataGroup(
          items: [item(.quickTimeMetadataLocationISO6709)],
          timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))))
      timed.assetWriterInput.markAsFinished()
    }
    writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    if marked { try addBoxes(to: url, handler: handler) }
    return url
  }

  private static func fillWithNoise(_ buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    if let base = CVPixelBufferGetBaseAddress(buffer) {
      arc4random_buf(base, CVPixelBufferGetDataSize(buffer))
    }
  }

  static func slowed(_ source: URL, by factor: Int32) async throws -> URL {
    let url = try folder().appending(path: "slow.mov")
    try FileManager.default.copyItem(at: source, to: url)
    let movie = AVMutableMovie(url: url)
    let duration = try await movie.load(.duration)
    movie.scale(
      CMTimeRange(start: .zero, duration: duration),
      toDuration: CMTimeMultiply(duration, multiplier: factor))
    try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
    return url
  }

  private static func silence() throws -> CMSampleBuffer {
    var stream = AudioStreamBasicDescription(
      mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
      mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(
      allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0,
      magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(
      allocator: nil, memoryBlock: nil, blockLength: 88200, blockAllocator: nil,
      customBlockSource: nil, offsetToData: 0, dataLength: 88200,
      flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    var sample: CMSampleBuffer?
    if let block, let format {
      CMBlockBufferFillDataBytes(
        with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: 88200)
      CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 44100,
        presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
    }
    guard let sample else { throw CocoaError(.fileWriteUnknown) }
    return sample
  }

  private static func waitUntilReady(_ input: AVAssetWriterInput, of writer: AVAssetWriter)
    async throws
  {
    for _ in 0..<10_000 {
      if input.isReadyForMoreMediaData { return }
      guard writer.status == .writing else { break }
      try await Task.sleep(for: .milliseconds(1))
    }
    throw writer.error ?? CocoaError(.fileWriteUnknown)
  }

  private static func addBoxes(to url: URL, handler: String?) throws {
    var data = Data(try Data(contentsOf: url))
    var position = 0
    var movie: Range<Int>?
    while position + 8 <= data.count {
      var size = number(data, position, 4)
      if size == 1 { size = number(data, position + 8, 8) }
      if data[(position + 4)..<(position + 8)] == Data("moov".utf8) {
        movie = position..<position + size
      }
      guard size >= 8 else { break }
      position += size
    }
    guard let movie else { throw CocoaError(.fileReadCorruptFile) }
    var children = Data()
    var child = movie.lowerBound + 8
    while child < movie.upperBound {
      let size = number(data, child, 4)
      var bytes = Data(data[child..<child + size])
      if bytes[4..<8] == Data("trak".utf8) {
        if let handler, let found = bytes.range(of: Data("mhlrmeta".utf8)) {
          bytes.replaceSubrange(found.lowerBound + 4..<found.upperBound, with: Data(handler.utf8))
        } else if let handler, let found = bytes.range(of: Data("\0\0\0\0\0\0\0\0meta".utf8)) {
          bytes.replaceSubrange(found.upperBound - 4..<found.upperBound, with: Data(handler.utf8))
        }
        bytes += box("udta", box("zzzz", marker))
        bytes.replaceSubrange(0..<4, with: big(bytes.count))
      }
      children += bytes
      child += size
    }
    children += box("gps ", marker) + box("zzzz", marker)
    children += box("udta", box("zzzz", marker) + box("loci", marker))
    data.replaceSubrange(movie.lowerBound + 4..<movie.lowerBound + 8, with: Data("free".utf8))
    data += box("moov", children)
    data += box("uuid", Data(count: 16) + marker) + box("zzzz", marker) + box("free", marker)
    try data.write(to: url)
  }

  private static func number(_ data: Data, _ offset: Int, _ count: Int) -> Int {
    data[offset..<offset + count].reduce(0) { $0 << 8 | Int($1) }
  }

  private static func box(_ type: String, _ body: Data) -> Data {
    big(body.count + 8) + Data(type.utf8) + body
  }

  private static func item(_ identifier: AVMetadataIdentifier) -> AVMetadataItem {
    let item = AVMutableMetadataItem()
    item.identifier = identifier
    item.value = "\(coordinates)\(place)" as NSString
    item.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
    item.extendedLanguageTag = "und"
    return item
  }

  private static func timedInput() throws -> AVAssetWriterInputMetadataAdaptor {
    let specification: [String: Any] = [
      kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String:
        AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue,
      kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
        kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String,
      kCMMetadataFormatDescriptionMetadataSpecificationKey_ExtendedLanguageTag as String: "und",
    ]
    var description: CMFormatDescription?
    CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
      allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
      metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &description)
    let input = AVAssetWriterInput(
      mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
    return AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
  }
}
