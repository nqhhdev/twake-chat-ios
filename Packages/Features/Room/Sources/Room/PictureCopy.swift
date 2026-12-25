import Domain
import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

@MainActor
protocol PasteboardWriting {
  var changeCount: Int { get }
  func write(_ data: Data, type: String)
}

struct SystemPasteboard: PasteboardWriting {
  var changeCount: Int { UIPasteboard.general.changeCount }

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
    to pasteboard: any PasteboardWriting, sizeLimit: Int = PictureCopy.sizeLimit,
    since changeCount: Int? = nil, stillAllowed: @MainActor () -> Bool = { true }
  ) async -> PictureCopyOutcome? {
    let changeCount = changeCount ?? pasteboard.changeCount
    guard media.size ?? 0 <= sizeLimit else { return .tooLarge }
    let data = try? await repository.content(media)
    guard !Task.isCancelled, pasteboard.changeCount == changeCount, stillAllowed() else {
      return nil
    }
    guard let data else { return .failed }
    guard data.count <= sizeLimit else { return .tooLarge }
    guard let type = type(of: data) else { return .failed }
    pasteboard.write(data, type: type)
    return .copied
  }
}

@MainActor @Observable
final class PictureCopier {
  private(set) var isCopying = false
  @ObservationIgnored private var task: Task<Void, Never>?

  @discardableResult
  func start(
    _ media: MediaReference, from repository: any MediaRepository,
    to pasteboard: any PasteboardWriting, stillAllowed: @escaping @MainActor () -> Bool,
    finished: @escaping @MainActor (PictureCopyOutcome?) -> Void
  ) -> Task<Void, Never>? {
    guard !isCopying else { return nil }
    isCopying = true
    let changeCount = pasteboard.changeCount
    let task = Task {
      let outcome = await PictureCopy.copy(
        media, from: repository, to: pasteboard, since: changeCount, stillAllowed: stillAllowed)
      guard !Task.isCancelled else { return }
      isCopying = false
      finished(outcome)
    }
    self.task = task
    return task
  }

  func cancel() {
    task?.cancel()
    task = nil
    isCopying = false
  }
}

extension RoomViewModel {
  func copyablePicture(_ messages: [TimelineMessage]) -> TimelineMessage? {
    guard messages.count == 1, let message = messages.first, case .image = message.body,
      message.media != nil, mediaAccess(to: message).isPermitted
    else { return nil }
    return message
  }

  func mayCopyPicture(_ message: TimelineMessage) -> Bool {
    copyablePicture([presentMessage(message)]) != nil
  }

  func menuContext(
    for message: TimelineMessage, media: [TimelineMessage]
  ) -> MessageActionContext {
    var context = actionContext(for: message, media: media)
    context.canCopyPicture = !isPreparingShare && copyablePicture(media) != nil
    return context
  }

  @discardableResult
  func startPictureCopy(
    _ messages: [TimelineMessage], to pasteboard: any PasteboardWriting = SystemPasteboard()
  ) -> Task<Void, Never>? {
    guard let message = copyablePicture(messages), let reference = message.media,
      !isPreparingShare
    else { return nil }
    isPreparingShare = true
    return pictureCopier.start(
      reference, from: media, to: pasteboard,
      stillAllowed: { [weak self] in self?.mayCopyPicture(message) == true },
      finished: { [weak self] outcome in
        guard let self else { return }
        isPreparingShare = false
        guard let outcome else { return }
        if outcome == .copied {
          showToast(outcome.text)
        } else {
          errorMessage = outcome.text
        }
      })
  }

  func cancelPictureCopy() {
    if pictureCopier.isCopying { isPreparingShare = false }
    pictureCopier.cancel()
  }
}
