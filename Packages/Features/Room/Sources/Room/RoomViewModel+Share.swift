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
    beginSend()
    defer { endSend() }
    var reply = share.files.isEmpty ? nil : takeReply()
    var refused: [MediaPreparer.Refusal] = []
    var failure: String?
    let limit = share.files.isEmpty ? nil : await media.maxUploadSize()
    for file in share.files {
      guard let loaded = AttachmentLoader.load(document: file, in: outgoingDirectory) else {
        continue
      }
      if await refusesGif(mimeType: loaded.mimeType, fileURL: loaded.fileURL) {
        failure = errorMessage
      } else {
        let isOverLimit = limit.map { (loaded.size ?? 0) > $0 } ?? false
        let continued = continuedSend(of: loaded)
        do {
          let ready = try await prepared(
            loaded, quality: isOverLimit ? .optimised : mediaGate.sendQuality,
            continued: continued)
          let isSent = await upload(
            attachment: ready.kind, fileURL: ready.fileURL, mimeType: ready.mimeType,
            size: ready.size, replyTo: Self.eventId(of: reply), continued: continued)
          if isSent { reply = nil } else { failure = errorMessage }
          AttachmentLoader.remove(ready)
        } catch is CancellationError {
          AttachmentLoader.remove(loaded)
          break
        } catch {
          refused.append(MediaPreparer.refusal(for: error))
        }
      }
      AttachmentLoader.remove(loaded)
    }
    if let reply, composerMode == .new { composerMode = reply }
    let refusal = refused.isEmpty ? nil : Self.refusalMessage(refused)
    let problems = [failure, refusal].compactMap { $0 }
    if !problems.isEmpty { errorMessage = problems.joined(separator: "\n") }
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
