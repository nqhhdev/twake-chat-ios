import Domain
import Foundation
import SwiftUI

extension RoomViewModel {
  public func receive(_ share: IncomingShare) {
    if case .loaded = state {
      Task { await apply(share) }
    } else {
      pendingShare = share
    }
  }

  func apply(_ share: IncomingShare) async {
    if let text = share.text, !text.isEmpty {
      draft = draft.isEmpty ? text : draft + "\n" + text
    }
    var refused = 0
    for file in share.files {
      guard let loaded = AttachmentLoader.load(document: file, in: outgoingDirectory) else {
        continue
      }
      if gifsOff, Self.isGif(mimeType: loaded.mimeType) {
        errorMessage = Self.gifsOffRefusal
      } else if let ready = try? await prepared(loaded) {
        await upload(
          attachment: ready.kind, fileURL: ready.fileURL, mimeType: ready.mimeType,
          size: ready.size)
        AttachmentLoader.remove(ready)
      } else {
        refused += 1
      }
      AttachmentLoader.remove(loaded)
    }
    if refused > 0 { errorMessage = Self.locationRefusal(refused) }
    share.done()
  }

  public func rejoin() async {
    guard isArchived, let rejoinRoom, !isRejoining else { return }
    isRejoining = true
    defer { isRejoining = false }
    errorMessage = nil
    if await rejoinRoom() {
      withAnimation { isArchived = false }
    } else {
      errorMessage = localized("Could not join this chat again. It may need an invitation.")
    }
  }
}

public struct IncomingShare {
  public let text: String?
  public let files: [URL]
  public let done: @MainActor () -> Void

  public init(text: String?, files: [URL], done: @escaping @MainActor () -> Void = {}) {
    self.text = text
    self.files = files
    self.done = done
  }
}
