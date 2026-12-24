import Domain
import Foundation

extension RoomViewModel {
  func loadStickerPacks() async {
    stickerPacks = await repository.stickerPacks()
  }

  public func send(sticker: Sticker) async {
    beginSend()
    defer { endSend() }
    errorMessage = nil
    sendCount += 1
    do {
      try await repository.send(sticker: sticker)
    } catch {
      errorMessage = Self.sendFailure(
        error, else: localized("Could not send the sticker. Please try again."))
    }
  }
}
