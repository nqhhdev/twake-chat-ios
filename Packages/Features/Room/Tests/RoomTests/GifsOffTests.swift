import Domain
import Foundation
import RoomTestSupport
import Testing

@testable import Room

@MainActor
struct GifsOffTests {
  private func gif(
    mimeType: String? = "image/gif", body: TimelineMessage.Body = .image(caption: nil)
  )
    -> TimelineMessage
  {
    TimelineMessage(
      eventId: "$g", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: body, media: MediaReference(source: "s", mimeType: mimeType))
  }

  private func room(gifsOn: Bool, details: FakeRoomDetailsRepository? = nil) -> (
    RoomViewModel, FakeTimelineRepository
  ) {
    let timeline = FakeTimelineRepository()
    timeline.gifsOn = gifsOn
    let room = RoomViewModel(
      roomId: "!r:example.org", roomName: "News", repository: timeline,
      media: FakeMediaRepository(), details: details, gifs: FakeGifRepository())
    return (room, timeline)
  }

  @Test func aChannelWithGifsOffHidesThePickerAndItsGifs() async {
    let (off, _) = room(gifsOn: false)
    await off.loadGifsAvailability()
    #expect(off.gifsOff)
    #expect(!off.gifsAvailable)
    let (on, _) = room(gifsOn: true)
    await on.loadGifsAvailability()
    #expect(!on.gifsOff)
    #expect(on.gifsAvailable)
  }

  @Test func onlyAGifPictureIsHiddenAndOnlyWhenGifsAreOff() {
    #expect(RoomViewModel.isHiddenGif(gif(), gifsOff: true))
    #expect(RoomViewModel.isHiddenGif(gif(mimeType: "IMAGE/GIF"), gifsOff: true))
    #expect(!RoomViewModel.isHiddenGif(gif(), gifsOff: false))
    #expect(!RoomViewModel.isHiddenGif(gif(mimeType: "image/png"), gifsOff: true))
    #expect(!RoomViewModel.isHiddenGif(gif(mimeType: nil), gifsOff: true))
    let document = gif(mimeType: nil, body: .file(name: "a.txt"))
    #expect(!RoomViewModel.isHiddenGif(document, gifsOff: true))
  }

  @Test func theOwnersSwitchInTheDetailsAppliesToTheOpenChat() async {
    let details = FakeRoomDetailsRepository()
    details.detailsResult = .success(
      RoomDetails(
        id: "!r:example.org", name: "News", topic: nil, alias: nil, isDirect: false,
        isEncrypted: false, isPublic: true, joinedMemberCount: 3))
    details.channel = ChannelSettings(isOwner: true, gifsEnabled: true)
    let (room, _) = room(gifsOn: true, details: details)
    await room.loadGifsAvailability()
    #expect(room.gifsAvailable)
    let info = room.makeDetails()
    await info?.load()
    await info?.setGifs(false)
    while room.gifsAvailable { await Task.yield() }
    #expect(room.gifsOff)
    await info?.setGifs(true)
    while !room.gifsAvailable { await Task.yield() }
    #expect(!room.gifsOff)
  }

  private func loaded(_ name: String, mimeType: String) throws -> AttachmentLoader.Loaded {
    let folder = FileManager.default.temporaryDirectory.appending(path: "gifs-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: name)
    try (mimeType == "image/gif" ? TestMedia.gif : TestMedia.png).write(to: url)
    return AttachmentLoader.Loaded(
      kind: .image(width: 1, height: 1), fileURL: url, mimeType: mimeType, size: 1)
  }

  private func picture(_ id: String, mimeType: String, batch: String? = "b") -> TimelineItem {
    TimelineItem(
      id: id,
      kind: .message(
        TimelineMessage(
          eventId: "$\(id)", senderId: "@bob:example.org", senderName: "Bob", isOwn: false,
          date: Date(timeIntervalSince1970: 1_700_000_000), body: .image(caption: nil),
          media: MediaReference(source: id, mimeType: mimeType), batchId: batch)))
  }

  private let target = RoomSummary(
    id: "!news", name: "News", lastMessageText: nil, lastMessageSender: nil, lastActivity: nil)

  private func forwarded(_ messages: [TimelineMessage], from room: RoomViewModel) async
    -> ForwardViewModel
  {
    let forward = ForwardViewModel(messages: messages, room: room)
    forward.toggle(target)
    await forward.send()
    return forward
  }

  @Test func aPickedGifIsRefusedInAChannelWithGifsOff() async throws {
    let (room, _) = room(gifsOn: false)
    await room.loadGifsAvailability()
    let gif = try loaded("a.gif", mimeType: "image/gif")
    let png = try loaded("b.png", mimeType: "image/png")
    let kept = await room.sendable([gif, png])
    #expect(kept.map(\.id) == [png.id])
    #expect(room.errorMessage == "GIFs are off in this chat, so GIF files cannot be sent here.")
    #expect(!FileManager.default.fileExists(atPath: gif.fileURL.path()))
  }

  @Test func aPickedGifIsKeptWhenGifsAreOn() async throws {
    let (room, _) = room(gifsOn: true)
    await room.loadGifsAvailability()
    let gif = try loaded("a.gif", mimeType: "image/gif")
    #expect(await room.sendable([gif]).map(\.id) == [gif.id])
    #expect(room.errorMessage == nil)
  }

  @Test func aSharedGifIsNotUploadedInAChannelWithGifsOff() async throws {
    let (room, timeline) = room(gifsOn: false)
    await room.loadGifsAvailability()
    let gif = try loaded("a.gif", mimeType: "image/gif")
    await room.send(
      attachment: gif.kind, fileURL: gif.fileURL, mimeType: gif.mimeType, size: gif.size)
    #expect(timeline.calls.isEmpty)
    #expect(room.errorMessage == "GIFs are off in this chat, so GIF files cannot be sent here.")
  }

  @Test func gifsSentTogetherStaySingleHiddenMessagesWhenGifsAreOff() {
    let items = [picture("1", mimeType: "image/gif"), picture("2", mimeType: "image/gif")]
    let off = TimelineRows.rows(from: items, gifsOff: true)
    #expect(off.allSatisfy { if case .message = $0 { true } else { false } })
    let on = TimelineRows.rows(from: items, gifsOff: false)
    #expect(on.count == 1)
    #expect(on.allSatisfy { if case .album = $0 { true } else { false } })
  }

  @Test func gifsShownBeforeTheRuleAnswersAreRegroupedWhenItDoes() async {
    let (room, timeline) = room(gifsOn: true)
    let gate = AsyncStream<Void>.makeStream()
    timeline.beforeGifRule = {
      for await _ in gate.stream { break }
    }
    let task = Task { await room.start() }
    while !timeline.calls.contains(.open) { await Task.yield() }
    timeline.publish([picture("1", mimeType: "image/gif"), picture("2", mimeType: "image/gif")])
    while room.rows.count != 2 { await Task.yield() }
    gate.continuation.yield()
    while !room.gifsRuleKnown { await Task.yield() }
    #expect(room.rows.count == 1)
    timeline.finish()
    await task.value
  }

  @Test func theMediaTabLeavesGifsOutWhenGifsAreOff() {
    let items = [picture("1", mimeType: "image/gif"), picture("2", mimeType: "image/png")]
    #expect(RoomContentViewModel.entries(in: items, kind: .media, gifsOff: true).map(\.id) == ["2"])
    #expect(
      RoomContentViewModel.entries(in: items, kind: .media, gifsOff: false).map(\.id) == [
        "2", "1",
      ])
  }

  @Test func aGifIsNotForwardedIntoAChannelWithGifsOff() async {
    let (room, timeline) = room(gifsOn: true)
    timeline.gifsOffRooms = ["!news"]
    let forward = await forwarded([gif()], from: room)
    #expect(timeline.calls.isEmpty)
    #expect(forward.summary(of: target) == "1 GIF not forwarded to News: GIFs are off there.")
    #expect(!forward.canRetry)
  }

  @Test func onlyTheGifsOfASelectionAreLeftOutOfAChannelWithGifsOff() async {
    let (room, timeline) = room(gifsOn: true)
    timeline.gifsOffRooms = ["!news"]
    let text = TimelineMessage(
      eventId: "$t", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("hi"))
    let forward = await forwarded([gif(), text], from: room)
    #expect(timeline.calls == [.forward("$t", "!news")])
    #expect(forward.summary(of: target) == "1 GIF not forwarded to News: GIFs are off there.")
  }

  @Test func aGifIsForwardedIntoAChannelWithGifsOn() async {
    let (room, timeline) = room(gifsOn: false)
    _ = await forwarded([gif()], from: room)
    #expect(timeline.calls == [.forward("$g", "!news")])
  }

  @Test func aForwardReportsBothTheRefusedGifsAndTheFailedMessages() async {
    let (room, timeline) = room(gifsOn: true)
    timeline.gifsOffRooms = ["!news"]
    timeline.actionResult = .failure(.requestFailed)
    let text = TimelineMessage(
      eventId: "$t", senderId: "@bob:example.org", senderName: "Bob", isOwn: false, date: .now,
      body: .text("hi"))
    let forward = await forwarded([gif(), text], from: room)
    #expect(
      forward.summary(of: target)
        == "1 message could not be forwarded. 1 GIF not forwarded to News: GIFs are off there.")
  }

  @Test func anUnknownRuleRefusesAForwardedGif() async {
    let (room, timeline) = room(gifsOn: true)
    timeline.gifsUnknownRooms = ["!news"]
    let forward = await forwarded([gif()], from: room)
    #expect(timeline.calls.isEmpty)
    #expect(
      forward.summary(of: target)
        == "1 GIF not forwarded to News: its settings could not be checked. Please try again.")
    #expect(forward.canRetry)
    timeline.gifsUnknownRooms = []
    await forward.send()
    #expect(timeline.calls == [.forward("$g", "!news")])
    #expect(forward.isComplete)
  }

  @Test func anUnknownRuleHidesGifsAndRefusesToSendThem() async throws {
    let (room, timeline) = room(gifsOn: true)
    timeline.isGifRuleUnknown = true
    let picked = try loaded("a.gif", mimeType: "image/gif")
    #expect(await room.sendable([picked]).isEmpty)
    #expect(room.gifsOff)
    #expect(!room.gifsAvailable)
    #expect(RoomViewModel.isHiddenGif(gif(), gifsOff: room.gifsOff))
    #expect(
      room.errorMessage
        == "Could not check this chat's settings, so the GIF was not sent. Please try again.")
  }

  @Test func aGifPickedBeforeTheRuleIsLoadedWaitsForIt() async throws {
    let (room, _) = room(gifsOn: false)
    let picked = try loaded("a.gif", mimeType: "image/gif")
    #expect(await room.sendable([picked]).isEmpty)
    #expect(room.errorMessage == "GIFs are off in this chat, so GIF files cannot be sent here.")
  }

  @Test(arguments: [nil, "application/octet-stream", "image/png"])
  func aGifIsKnownByItsNameOrItsFirstBytes(mimeType: String?) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "gifs-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let named = folder.appending(path: "a.GIF")
    let disguised = folder.appending(path: "b.png")
    let picture = folder.appending(path: "c.png")
    try TestMedia.png.write(to: named)
    try TestMedia.gif.write(to: disguised)
    try TestMedia.png.write(to: picture)
    #expect(RoomViewModel.isGif(mimeType: mimeType, fileURL: named))
    #expect(RoomViewModel.isGif(mimeType: mimeType, fileURL: disguised))
    #expect(!RoomViewModel.isGif(mimeType: mimeType, fileURL: picture))
  }

  @Test func aGifStickerIsNotSentWhereGifsAreOff() async {
    let (room, timeline) = room(gifsOn: false)
    await room.send(
      sticker: Sticker(
        id: "s", body: "wave", url: "mxc://s",
        media: MediaReference(source: "s", mimeType: "image/gif")))
    #expect(timeline.calls.isEmpty)
    #expect(room.errorMessage == "GIFs are off in this chat, so GIF files cannot be sent here.")
  }

  @Test func aGifSentAsAFileIsHiddenToo() {
    #expect(
      RoomViewModel.isHiddenGif(gif(mimeType: nil, body: .file(name: "a.gif")), gifsOff: true))
  }

  @Test func aChangeOfTheRuleReachesTheOpenChat() async {
    let (room, timeline) = room(gifsOn: true)
    let following = Task { await room.followGifRule() }
    while room.gifsOff { await Task.yield() }
    timeline.gifsOn = false
    timeline.changeGifRule()
    while !room.gifsOff { await Task.yield() }
    #expect(room.gifsRuleKnown)
    following.cancel()
    await following.value
  }

  @Test func aChangeOfTheRuleReachesTheOpenMediaTab() async {
    let timeline = FakeTimelineRepository()
    let tab = RoomContentViewModel(
      kind: .media, repository: timeline, media: FakeMediaRepository())
    let started = Task { await tab.start() }
    while !timeline.isFollowingGifRule { await Task.yield() }
    timeline.publish([picture("1", mimeType: "image/gif"), picture("2", mimeType: "image/png")])
    while tab.entries.count != 2 { await Task.yield() }
    timeline.gifsOn = false
    timeline.changeGifRule()
    while tab.entries.count != 1 { await Task.yield() }
    #expect(tab.entries.map(\.id) == ["2"])
    timeline.finish()
    await started.value
  }

  @Test(arguments: [false, true])
  func theRememberedRuleIsUsedBeforeTheServerAnswers(remembered: Bool) async {
    let (room, timeline) = room(gifsOn: remembered)
    timeline.rememberedGifs = remembered
    let gate = AsyncStream<Void>.makeStream()
    timeline.beforeGifRule = {
      for await _ in gate.stream { break }
    }
    let loading = Task { await room.loadGifsAvailability() }
    while !room.gifsRuleKnown { await Task.yield() }
    #expect(room.gifsOff == !remembered)
    #expect(room.hiddenGifReason == .off)
    gate.continuation.finish()
    await loading.value
    #expect(room.gifsOff == !remembered)
  }

  @Test func whileTheFirstAnswerLoadsThePlaceholderSaysNothing() async {
    let (room, timeline) = room(gifsOn: true)
    let gate = AsyncStream<Void>.makeStream()
    timeline.beforeGifRule = {
      for await _ in gate.stream { break }
    }
    let loading = Task { await room.loadGifsAvailability() }
    for _ in 0..<40 { await Task.yield() }
    #expect(room.gifsOff)
    #expect(room.hiddenGifReason == .checking)
    gate.continuation.finish()
    await loading.value
    #expect(!room.gifsOff)
  }

  @Test(arguments: [false, true])
  func withoutAServerTheRememberedRuleHolds(remembered: Bool) async {
    let (room, timeline) = room(gifsOn: true)
    timeline.isGifRuleUnknown = true
    timeline.rememberedGifs = remembered
    await room.loadGifsAvailability()
    #expect(room.gifsRuleKnown)
    #expect(room.gifsOff == !remembered)
  }

  @Test func withoutAServerOrAMemoryGifsStayHiddenUntilTheConnectionIsBack() async {
    let (room, timeline) = room(gifsOn: true)
    timeline.isGifRuleUnknown = true
    let following = Task { await room.followGifRule() }
    while !room.gifsRuleUnanswered { await Task.yield() }
    #expect(room.gifsOff)
    #expect(room.hiddenGifReason == .unchecked)
    timeline.isGifRuleUnknown = false
    timeline.changeGifRule()
    while room.gifsOff { await Task.yield() }
    #expect(room.gifsRuleKnown)
    following.cancel()
    await following.value
  }
}
