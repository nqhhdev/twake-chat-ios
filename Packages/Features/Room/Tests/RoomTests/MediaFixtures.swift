import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TestMedia {
  static let place = "Zzyzxville"
  static let coordinates = "+01.5000+002.5000/"

  static var png: Data { (try? picture(.png)) ?? Data() }
  static var gif: Data { (try? picture(.gif)) ?? Data() }

  static var xmp: Data {
    Data(
      """
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF \
      xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" \
      xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" \
      xmlns:exif="http://ns.adobe.com/exif/1.0/" photoshop:City="\(place)" \
      exif:GPSLatitude="1,30.0N" exif:GPSLongitude="2,30.0E"/></rdf:RDF></x:xmpmeta>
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
    frames: Int = 1, colorSpace: CFString = CGColorSpace.sRGB
  ) throws -> Data {
    guard let space = CGColorSpace(name: colorSpace),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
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
        kCGImagePropertyGPSLongitude: 2.5, kCGImagePropertyGPSLongitudeRef: "E",
      ]
      properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCity: place]
    }
    for _ in 0..<frames {
      CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    }
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }

  static func locatedJpeg(orientation: Int = 6) throws -> Data {
    var data = try picture(.jpeg, located: true, orientation: orientation)
    let segment = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + xmp
    let length = segment.count + 2
    data.insert(
      contentsOf: [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + segment, at: 2)
    return data + Data("....ftypmp42 motion \(place)".utf8)
  }

  static func locatedPng() throws -> Data {
    var data = try picture(.png, located: true, orientation: 6)
    let body = Data("XML:com.adobe.xmp\0\0\0\0\0".utf8) + xmp
    data.insert(contentsOf: pngChunk("iTXt", body), at: data.count - 12)
    return data
  }

  static func locatedGif(frames: Int = 3) throws -> Data {
    var data = try picture(.gif, frames: frames)
    let magic = [UInt8(1)] + (0...255).reversed().map { UInt8($0) } + [0]
    let block = Data([0x21, 0xFF, 0x0B]) + Data("XMP DataXMP".utf8) + xmp + Data(magic)
    data.insert(contentsOf: block, at: data.count - 1)
    return data
  }

  static func locatedWebP() throws -> Data {
    let jpeg = [UInt8](try picture(.jpeg, located: true, orientation: 6))
    var position = 2
    var exif = Data()
    while position + 4 < jpeg.count, jpeg[position] == 0xFF {
      let length = Int(jpeg[position + 2]) << 8 | Int(jpeg[position + 3])
      if jpeg[position + 1] == 0xE1 {
        exif = Data(jpeg[(position + 10)..<(position + 2 + length)])
        break
      }
      position += 2 + length
    }
    let pixel: [UInt8] = [0x2F, 0, 0, 0, 0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xFE, 0x07]
    var chunks = riffChunk("VP8X", Data([0x0C, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
    chunks += riffChunk("VP8L", Data(pixel))
    chunks += riffChunk("EXIF", exif)
    chunks += riffChunk("XMP ", xmp)
    return Data("RIFF".utf8) + little(chunks.count + 4) + Data("WEBP".utf8) + chunks
  }

  private static func little(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) }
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
    let length = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
    let crc = withUnsafeBytes(of: (~checksum).bigEndian) { Data($0) }
    return length + Data(type.utf8) + body + crc
  }

  static func video(_ type: AVFileType, located: Bool, timed: Bool = false) async throws -> URL {
    let url = try folder().appending(path: type == .mov ? "clip.mov" : "clip.mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: type)
    let video = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 32,
      ])
    let pixels = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 32,
      ])
    writer.add(video)
    if located {
      writer.metadata = [
        item(.quickTimeMetadataLocationISO6709), item(.quickTimeUserDataLocationISO6709),
        item(.identifier3GPUserDataLocation),
      ]
    }
    let metadata = timed ? try timedInput() : nil
    if let metadata { writer.add(metadata.assetWriterInput) }
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32ARGB, nil, &buffer)
    guard let buffer else { throw CocoaError(.fileWriteUnknown) }
    try await waitUntilReady(video, of: writer)
    pixels.append(buffer, withPresentationTime: .zero)
    video.markAsFinished()
    if let metadata {
      let group = AVTimedMetadataGroup(
        items: [item(.quickTimeMetadataLocationISO6709)],
        timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)))
      try await waitUntilReady(metadata.assetWriterInput, of: writer)
      metadata.append(group)
      metadata.assetWriterInput.markAsFinished()
    }
    writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    if located, type == .mp4 { try addAndroidPlace(to: url) }
    return url
  }

  private static func waitUntilReady(_ input: AVAssetWriterInput, of writer: AVAssetWriter)
    async throws
  {
    while !input.isReadyForMoreMediaData {
      guard writer.status == .writing else {
        throw writer.error ?? CocoaError(.fileWriteUnknown)
      }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  private static func addAndroidPlace(to url: URL) throws {
    var data = [UInt8](try Data(contentsOf: url))
    var position = 0
    var movie: Int?
    while position + 8 <= data.count {
      var size = data[position..<position + 4].reduce(0) { $0 << 8 | Int($1) }
      if size == 1 {
        size = data[(position + 8)..<(position + 16)].reduce(0) { $0 << 8 | Int($1) }
      }
      if data[(position + 4)..<(position + 8)].elementsEqual("moov".utf8) { movie = position }
      guard size >= 8 else { break }
      position += size
    }
    guard let movie else { throw CocoaError(.fileReadCorruptFile) }
    let size = data[movie..<movie + 4].reduce(0) { $0 << 8 | Int($1) }
    var header = Array(data[movie..<movie + size])
    let text = Data(coordinates.utf8)
    let place = box([0xA9] + Array("xyz".utf8), Data([0, UInt8(text.count), 0x15, 0xC7]) + text)
    header += [UInt8](box(Array("udta".utf8), place))
    let grown = withUnsafeBytes(of: UInt32(header.count).bigEndian) { [UInt8]($0) }
    header.replaceSubrange(0..<4, with: grown)
    data.replaceSubrange((movie + 4)..<(movie + 8), with: Array("free".utf8))
    data += header
    let xmpId: [UInt8] = [
      0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF,
      0xAC,
    ]
    data += [UInt8](box(Array("uuid".utf8), Data(xmpId) + xmp))
    try Data(data).write(to: url)
  }

  private static func box(_ type: [UInt8], _ body: Data) -> Data {
    withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { Data($0) } + Data(type) + body
  }

  private static func item(_ identifier: AVMetadataIdentifier) -> AVMetadataItem {
    let item = AVMutableMetadataItem()
    item.identifier = identifier
    item.value = coordinates as NSString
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
