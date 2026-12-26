import CoreGraphics
import Domain
import Foundation
import ImageIO
import PencilKit
import Testing
import UniformTypeIdentifiers

@testable import Room

struct PictureEditTests {
  private static let red: [UInt8] = [255, 0, 0, 255]
  private static let green: [UInt8] = [0, 255, 0, 255]
  private static let blue: [UInt8] = [0, 0, 255, 255]
  private static let white: [UInt8] = [255, 255, 255, 255]
  private static let black: [UInt8] = [0, 0, 0, 255]

  private static let heic =
    "AAAAJGZ0eXBoZWljAAAAAG1pZjFNaVBybWlhZk1pSEJoZWljAAABhm1ldGEAAAAAAAAAIWhkbHIAAAAAAAAA"
    + "AHBpY3QAAAAAAAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAADnBpdG0A"
    + "AAAAAAEAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAOZpcHJwAAAAxWlwY28AAAATY29s"
    + "cm5jbHgAAgACAAaAAAAADGNsbGkAywBAAAAAFGlzcGUAAAAAAAAAUAAAACgAAAAJaXJvdAAAAAAQcGl4aQAA"
    + "AAADCAgIAAAAcWh2Y0MBA3AAAACwAAAAAAAe8AD8/fj4AAALA6AAAQAXQAEMAf//A3AAAAMAsAAAAwAAAwAe"
    + "cCShAAEAI0IBAQNwAAADALAAAAMAAAMAHqAUIEHBTG4h7kWVTcCAgYAgogABAAlEAcBjyyERTZAAAAAZaXBt"
    + "YQAAAAAAAAABAAEGgQIDBYaEAAAAHmlsb2MAAAAARAAAAQABAAAAAQAAAboAAAB/AAAAAW1kYXQAAAAAAAAA"
    + "jwAAAHsoAa+j5IDf0v/6yY/4jt/3W/oPxZXVU4BC0gmOcsCHnM5XnNe50s3acE/yFVH6cHyVofX7xeCc81d+"
    + "BxG485UiRIJtGBncRT6e5cM0tYxE+Ey9CVYiF+dBsAKuKJ+SSJ/+awP9B/b+rYMggCnh777KHWc6qCy46kCp"
    + "eIA="

  private func offTheSharedPool<Value: Sendable>(
    _ work: @escaping @Sendable () -> Value
  ) async -> Value {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async { continuation.resume(returning: work()) }
    }
  }

  private func picture(
    width: Int, height: Int, alpha: Bool = false, paint: (CGContext) -> Void
  ) throws -> CGImage {
    let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: info.rawValue))
    paint(context)
    return try #require(context.makeImage())
  }

  private func quadrants(width: Int = 80, height: Int = 40) throws -> CGImage {
    try picture(width: width, height: height) { context in
      let half = CGSize(width: width / 2, height: height / 2)
      let colors: [(CGFloat, CGFloat, [UInt8])] = [
        (0, 1, Self.red), (1, 1, Self.green), (0, 0, Self.blue), (1, 0, Self.white),
      ]
      for (x, y, color) in colors {
        context.setFillColor(
          red: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255,
          blue: CGFloat(color[2]) / 255, alpha: 1)
        context.fill(
          CGRect(origin: CGPoint(x: x * half.width, y: y * half.height), size: half))
      }
    }
  }

  private func file(
    _ image: CGImage, as type: UTType, properties: [CFString: Any] = [:], in folder: URL
  ) throws -> URL {
    let url = folder.appending(
      path: "\(UUID().uuidString).\(type.preferredFilenameExtension ?? "bin")")
    let destination = try #require(
      CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return url
  }

  private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
    let one = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    var bytes = [UInt8](repeating: 0, count: 4)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try #require(
        CGContext(
          data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return bytes
  }

  private func isClose(_ one: [UInt8], _ other: [UInt8]) -> Bool {
    zip(one, other).allSatisfy { abs(Int($0) - Int($1)) <= 40 }
  }

  @Test func cropThenAQuarterTurnGivesTheSizeAndCorners() throws {
    let edited = try #require(
      PictureEdit.apply(
        [.crop(CGRect(x: 0.25, y: 0, width: 0.75, height: 1)), .rotate], to: try quadrants()))
    #expect(edited.width == 40)
    #expect(edited.height == 60)
    #expect(isClose(try pixel(edited, 1, 1), Self.blue))
    #expect(isClose(try pixel(edited, 38, 1), Self.red))
    #expect(isClose(try pixel(edited, 1, 58), Self.white))
    #expect(isClose(try pixel(edited, 38, 58), Self.green))
  }

  @Test func theHiddenRegionIsCoveredAndTheRestIsKept() throws {
    let edited = try #require(
      PictureEdit.apply(
        [.hide(CGRect(x: 0, y: 0, width: 0.5, height: 0.5))], to: try quadrants()))
    #expect(try pixel(edited, 0, 0) == Self.black)
    #expect(try pixel(edited, 39, 19) == Self.black)
    #expect(isClose(try pixel(edited, 40, 0), Self.green))
    #expect(isClose(try pixel(edited, 0, 20), Self.blue))
  }

  @Test func nothingUnderTheCoverReachesTheSentFile() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let plain = try quadrants()
    let secret = try picture(width: 80, height: 40) { context in
      context.draw(plain, in: CGRect(x: 0, y: 0, width: 80, height: 40))
      context.setFillColor(red: 1, green: 0, blue: 1, alpha: 1)
      context.fill(CGRect(x: 8, y: 26, width: 20, height: 8))
    }
    var sent: [Data] = []
    for image in [plain, secret] {
      let source = try file(image, as: .png, in: folder)
      let output = try await PictureEdit.write(
        [.hide(CGRect(x: 0, y: 0, width: 0.5, height: 0.5))], editing: source, in: folder)
      sent.append(try Data(contentsOf: output.url))
    }
    #expect(sent[0] == sent[1])
  }

  @Test func theEditedPictureHasNoLocationAndStandsUpright() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try file(
      try quadrants(), as: .jpeg,
      properties: [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyGPSDictionary: [
          kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N",
          kCGImagePropertyGPSLongitude: 2.5, kCGImagePropertyGPSLongitudeRef: "E",
        ],
      ], in: folder)
    #expect(try properties(of: source)[kCGImagePropertyGPSDictionary] != nil)
    let output = try await PictureEdit.write(
      [.crop(CGRect(x: 0, y: 0, width: 1, height: 0.5))], editing: source, in: folder)
    let written = try properties(of: output.url)
    #expect(written[kCGImagePropertyGPSDictionary] == nil)
    #expect((written[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    #expect(output.type == .jpeg)
    #expect(output.width == 40)
    #expect(output.height == 40)
    let image = try #require(PictureEdit.decode(output.url))
    #expect(isClose(try pixel(image, 2, 2), Self.blue))
    #expect(isClose(try pixel(image, 37, 2), Self.red))
  }

  private func properties(of file: URL) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
    return try #require(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
  }

  @Test func aHeicPictureIsEditedIntoAJpeg() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "photo.heic")
    try #require(Data(base64Encoded: Self.heic)).write(to: source)
    #expect(PictureEdit.isEditable(source))
    let output = try await PictureEdit.write([.rotate], editing: source, in: folder)
    #expect(output.type == .jpeg)
    #expect(output.url.pathExtension == "jpg")
    #expect(output.width == 40)
    #expect(output.height == 80)
  }

  @Test func transparencyIsKeptAndACoverIsOpaque() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clear = try picture(width: 40, height: 40, alpha: true) { _ in }
    let source = try file(clear, as: .png, in: folder)
    let output = try await PictureEdit.write(
      [.hide(CGRect(x: 0, y: 0, width: 0.5, height: 1))], editing: source, in: folder)
    #expect(output.type == .png)
    let image = try #require(PictureEdit.decode(output.url))
    #expect(try pixel(image, 5, 5) == Self.black)
    #expect(try pixel(image, 30, 5)[3] == 0)
  }

  @Test func aVeryLargePictureIsBoundedWhenDecoded() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try file(try quadrants(width: 5000, height: 4000), as: .jpeg, in: folder)
    let output = try await PictureEdit.write([.rotate], editing: source, in: folder)
    #expect(output.width * output.height <= PictureEdit.maxPixels)
    #expect(output.height > output.width)
    #expect(output.height > 4000)
  }

  @Test func drawingAndTextArePartOfThePicture() async throws {
    let plain = try picture(width: 100, height: 100) { context in
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
    }
    let points = [CGPoint(x: 5, y: 10), CGPoint(x: 45, y: 10)].enumerated().map { index, point in
      PKStrokePoint(
        location: point, timeOffset: Double(index), size: CGSize(width: 8, height: 8), opacity: 1,
        force: 1, azimuth: 0, altitude: 0)
    }
    let stroke = PKStroke(
      ink: PKInk(.pen, color: .black),
      path: PKStrokePath(controlPoints: points, creationDate: Date()))
    let drawing = PKDrawing(strokes: [stroke])
    let rendered = await offTheSharedPool {
      PictureEdit.apply([.draw(drawing, canvas: CGSize(width: 50, height: 50))], to: plain)
    }
    let drawn = try #require(rendered)
    #expect(try pixel(drawn, 50, 20) != Self.white)
    #expect(try pixel(drawn, 50, 80) == Self.white)
    let written = try #require(
      PictureEdit.apply([.text("Hello", centre: CGPoint(x: 0.5, y: 0.5))], to: plain))
    #expect(try pixel(written, 50, 50) != Self.white)
    #expect(try pixel(written, 5, 5) == Self.white)
  }

  @Test func applyingStepsForThePreviewLeavesTheFileAsItWas() throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try file(try quadrants(), as: .png, in: folder)
    let before = try Data(contentsOf: source)
    let base = try #require(PictureEdit.decode(source))
    _ = PictureEdit.apply([.rotate, .hide(PictureEdit.full)], to: base)
    #expect(try Data(contentsOf: source) == before)
  }

  @Test func theEditedItemKeepsItsIdAndTakesTheNewFileFacts() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try file(try quadrants(), as: .png, in: folder)
    let item = AttachmentLoader.Loaded(
      kind: .image(width: 80, height: 40), fileURL: source, mimeType: "image/png", size: 1)
    let edited = try await item.edited([.rotate], in: folder)
    #expect(edited.id == item.id)
    #expect(edited.kind == .image(width: 40, height: 80))
    #expect(edited.mimeType == "image/png")
    #expect(edited.size == MediaPreparer.fileSize(edited.fileURL))
    #expect(edited.fileURL != source)
  }

  @Test func aCoverAfterACropAndATurnCoversTheShownPlace() throws {
    let edited = try #require(
      PictureEdit.apply(
        [
          .crop(CGRect(x: 0.25, y: 0, width: 0.75, height: 1)), .rotate,
          .hide(CGRect(x: 0, y: 0, width: 0.5, height: 0.25)),
        ], to: try quadrants()))
    #expect(try pixel(edited, 1, 1) == Self.black)
    #expect(try pixel(edited, 19, 14) == Self.black)
    #expect(isClose(try pixel(edited, 38, 1), Self.red))
    #expect(isClose(try pixel(edited, 1, 16), Self.blue))
  }

  @Test func anEditedPictureCanBeEditedAgain() async throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try file(try quadrants(), as: .png, in: folder)
    let first = try await PictureEdit.write([.rotate], editing: source, in: folder)
    let second = try await PictureEdit.write(
      [.hide(CGRect(x: 0, y: 0, width: 1, height: 0.5))], editing: first.url, in: folder)
    #expect(second.width == 40)
    #expect(second.height == 80)
    let image = try #require(PictureEdit.decode(second.url))
    #expect(try pixel(image, 10, 10) == Self.black)
    #expect(isClose(try pixel(image, 1, 78), Self.white))
    #expect(isClose(try pixel(image, 38, 78), Self.green))
  }

  @Test func replacingAndRemovingDeleteTheOldCopy() throws {
    func copy() throws -> URL { try TestMedia.file(Data("copy".utf8), named: "a.png") }
    func exists(_ file: URL) -> Bool {
      FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }
    func item(_ id: UUID, _ file: URL) -> AttachmentLoader.Loaded {
      AttachmentLoader.Loaded(
        id: id, kind: .image(width: 1, height: 1), fileURL: file, mimeType: "image/png", size: 4)
    }
    let id = UUID()
    let old = try copy()
    let new = try copy()
    var items = [item(id, old)]
    AttachmentLoader.replace(item(id, new), in: &items)
    #expect(items.map(\.fileURL) == [new])
    #expect(!exists(old))
    #expect(exists(new))
    let orphan = try copy()
    AttachmentLoader.replace(item(UUID(), orphan), in: &items)
    #expect(!exists(orphan))
    AttachmentLoader.remove(items[0], from: &items)
    #expect(items.isEmpty)
    #expect(!exists(new))
  }

  @Test func textWrapsTheSameAtEverySize() {
    let long = String(repeating: "a long line of words ", count: 8)
    let layouts = [CGSize(width: 300, height: 600), CGSize(width: 2048, height: 4096)].map {
      PictureEdit.textLayout(long, in: $0, centre: CGPoint(x: 0.5, y: 0.5), scale: 1)
    }
    #expect(layouts[0].frame == layouts[1].frame)
    #expect(layouts[0].frame.height > 150)
    #expect(layouts[0].frame.width <= 901)
  }

  @Test func aCoverAreaGrowsInsideThePicture() {
    let area = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    #expect(PictureEdit.resized(area, by: 4) == PictureEdit.full)
    #expect(
      PictureEdit.resized(area, by: 0.5) == CGRect(x: 0.625, y: 0.625, width: 0.25, height: 0.25))
  }

  @Test func animatedPicturesAndOtherFilesAreNotEditable() throws {
    let folder = try TestMedia.folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let image = try quadrants()
    #expect(PictureEdit.isEditable(try file(image, as: .png, in: folder)))
    #expect(PictureEdit.isEditable(try file(image, as: .jpeg, in: folder)))
    #expect(!PictureEdit.isEditable(try file(image, as: .gif, in: folder)))
    let animated = folder.appending(path: "animated.png")
    let destination = try #require(
      CGImageDestinationCreateWithURL(animated as CFURL, UTType.png.identifier as CFString, 2, nil))
    for delay in [0.1, 0.2] {
      CGImageDestinationAddImage(
        destination, image,
        [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]] as CFDictionary)
    }
    try #require(CGImageDestinationFinalize(destination))
    #expect(!PictureEdit.isEditable(animated))
    #expect(!PictureEdit.isEditable(try TestMedia.file(Data("text".utf8), named: "a.jpg")))
  }

  @Test func theCropStaysInsideThePictureAndKeepsItsRatio() {
    let size = CGSize(width: 200, height: 100)
    let square = PictureEdit.centredCrop(aspect: 1, in: size)
    #expect(square == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
    let grown = PictureEdit.resized(
      square, corner: .bottomRight, by: CGSize(width: 1, height: 1), aspect: 1, in: size)
    #expect(grown == square)
    let shrunk = PictureEdit.resized(
      square, corner: .topLeft, by: CGSize(width: 0.25, height: 0), aspect: 1, in: size)
    #expect(shrunk == CGRect(x: 0.5, y: 0.5, width: 0.25, height: 0.5))
    let moved = PictureEdit.moved(square, by: CGSize(width: 2, height: -2))
    #expect(moved == CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
  }
}
