import Domain
import Foundation

extension RoomViewModel {
  func loadStickerPacks() async {
    stickerPacks = await repository.stickerPacks()
  }

  var shownStickerPacks: [StickerPack] {
    guard gifsOff else { return stickerPacks }
    return stickerPacks.compactMap { pack in
      let stills = pack.stickers.filter { !GifFormat.isGif(mimeType: $0.media.mimeType) }
      return stills.isEmpty
        ? nil : StickerPack(id: pack.id, name: pack.name, avatar: pack.avatar, stickers: stills)
    }
  }

  public func send(sticker: Sticker) async {
    beginSend()
    defer { endSend() }
    errorMessage = nil
    if GifFormat.isGif(mimeType: sticker.media.mimeType), let refusal = await gifRefusal() {
      errorMessage = refusal
      return
    }
    returnToLiveForSend()
    sendCount += 1
    do {
      await SendTurns.pass(roomId)
      try await repository.send(sticker: sticker)
    } catch {
      errorMessage = Self.sendFailure(
        error, else: localized("Could not send the sticker. Please try again."))
    }
  }
}
