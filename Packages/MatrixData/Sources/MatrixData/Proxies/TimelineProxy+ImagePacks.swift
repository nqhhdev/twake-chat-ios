import Domain
import Foundation
import MatrixRustSDK

extension TimelineProxy {
  public func stickerPacks() async -> [StickerPack] {
    var seen = Set<String>()
    return await imagePacks().compactMap { pack in
      ImagePackMapper.pack(
        id: pack.id, content: pack.content, fallbackName: pack.fallbackName,
        source: Self.mediaSourceJSON)
    }
    .filter { seen.insert($0.id).inserted }
  }

  public func emotes() async -> [Emote] {
    var seen = Set<String>()
    let emotes = await imagePacks().flatMap { pack in
      ImagePackMapper.emotes(content: pack.content, source: Self.mediaSourceJSON)
    }
    .filter { seen.insert($0.shortcode).inserted }
    knownEmotes = Dictionary(emotes.map { ($0.shortcode, $0.url) }, uniquingKeysWith: { a, _ in a })
    return emotes
  }

  static func mediaSourceJSON(_ url: String) -> String? {
    try? MediaSource.fromUrl(url: url).toJson()
  }

  private func imagePacks() async -> [ImagePackContent] {
    guard let opened else { return [] }
    let account = (try? opened.client.userId) ?? ""
    return await ImagePackCache.shared.roomPacks(accountId: account, roomId: roomId) {
      await self.makeImagePacks()
    }
  }

  private func makeImagePacks() async -> [ImagePackContent] {
    guard let opened else { return [] }
    let client = opened.client.client
    var packs: [ImagePackContent] = []
    if let user = ImagePackMapper.eventContent(
      try? await client.accountData(eventType: ImagePackMapper.userPackType))
    {
      packs.append(
        ImagePackContent(id: "user", content: user, fallbackName: localized("My stickers")))
    }
    for pack in RoomStateSnapshot.roomPacks(in: await roomStateEvents()) {
      packs.append(
        ImagePackContent(
          id: "room:\(roomId):\(pack.key)", content: pack.content,
          fallbackName: pack.key.isEmpty ? localized("Chat stickers") : pack.key))
    }
    let raw = (try? await client.accountData(eventType: ImagePackMapper.packRoomsType)) ?? ""
    let account = (try? opened.client.userId) ?? ""
    let roomId = roomId
    packs += await ImagePackCache.shared.foreignPacks(accountId: account, accountData: raw) {
      await Self.foreignPacks(client: client, raw: raw, currentRoomId: roomId)
    }
    return packs
  }

  private static func foreignPacks(client: Client, raw: String, currentRoomId: String) async
    -> [ImagePackContent]
  {
    let listed = ImagePackMapper.eventContent(raw).map(ImagePackMapper.packRooms) ?? []
    var packs: [ImagePackContent] = []
    for packRoom in listed where packRoom.roomId != currentRoomId {
      let other = packRoom.roomId
      let key = packRoom.stateKey
      let path =
        "rooms/\(ClientServerRequest.encode(other))/state/\(ImagePackMapper.roomPackType)/"
        + ClientServerRequest.encode(key)
      guard let request = ClientServerRequest.make(client: client, path: path),
        let content = await ClientServerRequest.object(request)
      else { continue }
      packs.append(
        ImagePackContent(
          id: "room:\(other):\(key)", content: content,
          fallbackName: key.isEmpty ? "Stickers" : key))
    }
    return packs
  }

  public func send(sticker: Sticker) async throws(TimelineError) {
    try await requireEncryption()
    let room = try openedState().room
    let content = ImagePackMapper.stickerContent(sticker, threadRoot: threadRoot)
    guard let data = try? JSONSerialization.data(withJSONObject: content),
      let json = String(data: data, encoding: .utf8)
    else { throw .requestFailed }
    do {
      _ = try await room.sendRaw(eventType: "m.sticker", content: json)
    } catch {
      throw Self.failure("sendSticker", error)
    }
  }
}
