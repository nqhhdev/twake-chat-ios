import CoreGraphics
import Domain
import Foundation
import ImageIO
import PencilKit
import UIKit
import UniformTypeIdentifiers

enum PictureEdit {
  enum Step: Sendable {
    case rotate
    case crop(CGRect)
    case hide(CGRect)
    case draw(PKDrawing, canvas: CGSize)
    case text(String, centre: CGPoint)
  }

  enum Corner: CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight
  }

  struct Output: Sendable {
    let url: URL
    let type: UTType
    let width: Int
    let height: Int
    let size: Int?
  }

  enum Failure: Error {
    case unreadable
  }

  static let maxPixels = 4096 * 4096
  static let previewPixels = 2048 * 2048
  static let jpegQuality = 0.92
  static let smallestCrop: CGFloat = 0.05
  static let full = CGRect(x: 0, y: 0, width: 1, height: 1)

  static func isEditable(_ file: URL) -> Bool {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier), type.conforms(to: .image), type != .gif
    else { return false }
    let isAnimatable = type == .png || type == .webP
    return !isAnimatable || CGImageSourceGetCount(source) == 1
  }

  static func decode(_ file: URL, maxPixels: Int = maxPixels) -> CGImage? {
    let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(file as CFURL, uncached),
      let shown = ImageDecoding.shownSize(of: file)
    else { return nil }
    let area = Double(shown.width) * Double(shown.height)
    let ratio = min(1, (Double(maxPixels) / max(1, area)).squareRoot())
    let longest = Int(Double(max(shown.width, shown.height)) * ratio)
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, longest),
        kCGImageSourceDecodeRequest: kCGImageSourceDecodeToSDR,
      ] as [CFString: Any]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  static func apply(_ steps: [Step], to image: CGImage) -> CGImage? {
    steps.reduce(Optional(image)) { image, step in
      image.flatMap { apply(step, to: $0) }
    }
  }

  static func pixels(of rect: CGRect, width: Int, height: Int) -> CGRect {
    CGRect(
      x: rect.minX * CGFloat(width), y: rect.minY * CGFloat(height),
      width: rect.width * CGFloat(width), height: rect.height * CGFloat(height)
    )
    .integral
    .intersection(CGRect(x: 0, y: 0, width: width, height: height))
  }

  static func textFontSize(in size: CGSize) -> CGFloat {
    max(min(size.width, size.height) * 0.07, 1)
  }

  static func centredCrop(aspect: CGFloat, in size: CGSize) -> CGRect {
    guard aspect > 0, size.width > 0, size.height > 0 else { return full }
    let relative = aspect * size.height / size.width
    let width = min(1, relative)
    let height = min(1, 1 / relative)
    return CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
  }

  static func moved(_ rect: CGRect, by delta: CGSize) -> CGRect {
    CGRect(
      x: min(max(rect.minX + delta.width, 0), 1 - rect.width),
      y: min(max(rect.minY + delta.height, 0), 1 - rect.height),
      width: rect.width, height: rect.height)
  }

  static func resized(
    _ rect: CGRect, corner: Corner, by delta: CGSize, aspect: CGFloat?, in size: CGSize
  ) -> CGRect {
    let isLeft = corner == .topLeft || corner == .bottomLeft
    let isTop = corner == .topLeft || corner == .topRight
    let anchor = CGPoint(x: isLeft ? rect.maxX : rect.minX, y: isTop ? rect.maxY : rect.minY)
    let room = CGSize(
      width: isLeft ? anchor.x : 1 - anchor.x, height: isTop ? anchor.y : 1 - anchor.y)
    var width = rect.width + (isLeft ? -delta.width : delta.width)
    var height = rect.height + (isTop ? -delta.height : delta.height)
    width = min(max(width, smallestCrop), room.width)
    height = min(max(height, smallestCrop), room.height)
    if let aspect, aspect > 0, size.width > 0, size.height > 0 {
      let relative = aspect * size.height / size.width
      height = width / relative
      if height > room.height {
        height = room.height
        width = height * relative
      }
    }
    return CGRect(
      x: isLeft ? anchor.x - width : anchor.x, y: isTop ? anchor.y - height : anchor.y,
      width: width, height: height)
  }

  @MediaWork
  static func write(_ steps: [Step], editing file: URL, in account: URL) throws -> Output {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let identifier = CGImageSourceGetType(source) as String?,
      let base = decode(file),
      let image = apply(steps, to: base)
    else { throw Failure.unreadable }
    let isTransparent = try MediaPreparer.hasTransparency(source, at: 0)
    let type: UTType = identifier == UTType.png.identifier || isTransparent ? .png : .jpeg
    let folder = try OutgoingFiles.newFolder(in: account)
    var keepsFolder = false
    defer { if !keepsFolder { OutgoingFiles.discard(folder) } }
    let url = folder.appending(path: MediaPreparer.name(file, as: type))
    guard
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL, type.identifier as CFString, 1, nil)
    else { throw Failure.unreadable }
    let options = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { throw Failure.unreadable }
    OutgoingFiles.protect(url)
    keepsFolder = true
    return Output(
      url: url, type: type, width: image.width, height: image.height,
      size: MediaPreparer.fileSize(url))
  }

  private static func apply(_ step: Step, to image: CGImage) -> CGImage? {
    let width = image.width
    let height = image.height
    let whole = CGRect(x: 0, y: 0, width: width, height: height)
    switch step {
    case .rotate:
      guard let context = context(width: height, height: width, like: image) else { return nil }
      context.translateBy(x: 0, y: CGFloat(width))
      context.rotate(by: -.pi / 2)
      context.draw(image, in: whole)
      return context.makeImage()
    case .crop(let rect):
      let area = pixels(of: rect, width: width, height: height)
      guard !area.isEmpty,
        let context = context(width: Int(area.width), height: Int(area.height), like: image)
      else { return nil }
      context.draw(
        image,
        in: whole.offsetBy(dx: -area.minX, dy: area.maxY - CGFloat(height)))
      return context.makeImage()
    case .hide(let rect):
      guard let context = context(width: width, height: height, like: image) else { return nil }
      context.draw(image, in: whole)
      var area = pixels(of: rect, width: width, height: height)
      area.origin.y = CGFloat(height) - area.maxY
      context.setShouldAntialias(false)
      context.setFillColor(CGColor(gray: 0, alpha: 1))
      context.fill(area)
      return context.makeImage()
    case .draw(let drawing, let canvas):
      guard canvas.width > 0, let context = context(width: width, height: height, like: image)
      else { return nil }
      context.draw(image, in: whole)
      var overlay: CGImage?
      UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
        overlay =
          drawing.image(
            from: CGRect(origin: .zero, size: canvas), scale: CGFloat(width) / canvas.width
          ).cgImage
      }
      if let overlay { context.draw(overlay, in: whole) }
      return context.makeImage()
    case .text(let text, let centre):
      guard let context = context(width: width, height: height, like: image) else { return nil }
      context.draw(image, in: whole)
      draw(text, centre: centre, in: context, size: whole.size)
      return context.makeImage()
    }
  }

  private static func draw(_ text: String, centre: CGPoint, in context: CGContext, size: CGSize) {
    let fontSize = textFontSize(in: size)
    let written = NSAttributedString(
      string: text,
      attributes: [
        .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
        .foregroundColor: UIColor.white,
      ])
    let bounds = written.boundingRect(
      with: CGSize(width: size.width * 0.9, height: size.height),
      options: .usesLineFragmentOrigin, context: nil)
    let frame = CGRect(
      x: centre.x * size.width - bounds.width / 2, y: centre.y * size.height - bounds.height / 2,
      width: bounds.width, height: bounds.height
    ).integral
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(context)
    UIColor.black.withAlphaComponent(0.6).setFill()
    UIBezierPath(
      roundedRect: frame.insetBy(dx: -fontSize * 0.35, dy: -fontSize * 0.15),
      cornerRadius: fontSize * 0.3
    ).fill()
    written.draw(with: frame, options: .usesLineFragmentOrigin, context: nil)
    UIGraphicsPopContext()
  }

  private static func context(width: Int, height: Int, like image: CGImage) -> CGContext? {
    let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
    let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    let alpha: CGImageAlphaInfo = isOpaque ? .noneSkipLast : .premultipliedLast
    return CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: own ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: alpha.rawValue)
  }
}
