import Domain
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

@MainActor
protocol PasteboardWriting {
  func write(_ data: Data, type: String)
}

struct SystemPasteboard: PasteboardWriting {
  func write(_ data: Data, type: String) {
    UIPasteboard.general.setData(data, forPasteboardType: type)
  }
}

enum PictureCopyOutcome: Equatable {
  case copied
  case tooLarge
  case failed

  var text: String {
    switch self {
    case .copied: localized("Picture copied")
    case .tooLarge: localized("This picture is too large to copy.")
    case .failed: localized("Could not copy the picture.")
    }
  }
}

enum PictureCopy {
  static let sizeLimit = 50 * 1024 * 1024

  static func type(of data: Data) -> String? {
    guard
      let source = CGImageSourceCreateWithData(
        data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      CGImageSourceGetCount(source) > 0,
      let identifier = CGImageSourceGetType(source) as String?,
      UTType(identifier)?.conforms(to: .image) == true
    else { return nil }
    return identifier
  }

  @MainActor static func copy(
    _ media: MediaReference, from repository: any MediaRepository,
    to pasteboard: any PasteboardWriting, sizeLimit: Int = PictureCopy.sizeLimit
  ) async -> PictureCopyOutcome {
    guard media.size ?? 0 <= sizeLimit else { return .tooLarge }
    guard let data = try? await repository.content(media) else { return .failed }
    guard data.count <= sizeLimit else { return .tooLarge }
    guard let type = type(of: data) else { return .failed }
    pasteboard.write(data, type: type)
    return .copied
  }
}

extension RoomViewModel {
  func copyablePicture(_ messages: [TimelineMessage]) -> TimelineMessage? {
    guard messages.count == 1, let message = messages.first, case .image = message.body,
      message.media != nil, mediaAccess(to: message) == .shown
    else { return nil }
    return message
  }

  func menuContext(
    for message: TimelineMessage, media: [TimelineMessage]
  ) -> MessageActionContext {
    var context = actionContext(for: message, media: media)
    context.canCopyPicture = copyablePicture(media) != nil
    return context
  }

  func copyPicture(
    _ messages: [TimelineMessage], to pasteboard: any PasteboardWriting = SystemPasteboard()
  ) async {
    guard let message = copyablePicture(messages), let reference = message.media,
      !isPreparingShare
    else { return }
    isPreparingShare = true
    defer { isPreparingShare = false }
    let outcome = await PictureCopy.copy(reference, from: media, to: pasteboard)
    if outcome == .copied {
      showToast(outcome.text)
    } else {
      errorMessage = outcome.text
    }
  }
}
