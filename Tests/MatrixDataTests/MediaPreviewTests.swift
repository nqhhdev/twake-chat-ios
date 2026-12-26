import Domain
import DomainTestSupport
import Foundation
import Testing

@testable import MatrixData

struct MediaPreviewProxyTests {
  @Test func theLastKnownPolicyIsStillThereAfterARelaunch() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "previews-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "media-preview.json")
    #expect(MediaPreviewCache(file: file).read() == nil)
    let config = MediaPreviewConfig(previews: .never, showsInviteAvatars: false)
    MediaPreviewCache(file: file).write(config)
    #expect(MediaPreviewCache(file: file).read() == config)
  }

  @Test func theStoreWithoutAccountDataAnswersNothing() {
    #expect(MediaPreviewProxy.config(previews: nil, avatars: nil) == nil)
  }

  @Test func anUnsetFieldOfTheAccountDataIsTheSdkDefault() {
    #expect(
      MediaPreviewProxy.config(previews: .private, avatars: nil)
        == MediaPreviewConfig(previews: .privateChats, showsInviteAvatars: true))
    #expect(
      MediaPreviewProxy.config(previews: nil, avatars: .off)
        == MediaPreviewConfig(previews: .always, showsInviteAvatars: false))
  }

  @Test(arguments: MediaPreviews.allCases)
  func everyChoiceReadsBackAsItself(previews: MediaPreviews) {
    let content = MediaPreviewDocument.setting(.previews(previews), in: nil)
    #expect(MediaPreviewDocument.config(content).previews == previews)
  }

  @Test func aChangeWritesTheUnstableEventWhenThereIsNoStableOne() async throws {
    let account = FakeAccount()

    try await MediaPreviewDocument.write(.previews(.never), to: account)

    #expect(await account.written == [MediaPreviewDocument.unstableType])
    #expect(try await MediaPreviewDocument.current(in: account).previews == .never)
  }

  @Test func aStableEventIsWrittenTooAndKeepsItsOtherFields() async throws {
    let account = FakeAccount([
      MediaPreviewDocument.stableType:
        #"{"media_previews":"on","invite_avatars":"off","org.example.extra":1}"#
    ])

    try await MediaPreviewDocument.write(.previews(.never), to: account)

    let stable = MediaPreviewDocument.object(
      await account.events[MediaPreviewDocument.stableType])
    #expect(stable["media_previews"] as? String == "off")
    #expect(stable["invite_avatars"] as? String == "off")
    #expect(stable["org.example.extra"] as? Int == 1)
    #expect(
      try await MediaPreviewDocument.current(in: account)
        == MediaPreviewConfig(previews: .never, showsInviteAvatars: false))
  }

  @Test func aRefusedStableWritePutsTheUnstableValueBack() async throws {
    let before = #"{"media_previews":"private"}"#
    let account = FakeAccount(
      [
        MediaPreviewDocument.stableType: #"{"media_previews":"on"}"#,
        MediaPreviewDocument.unstableType: before,
      ], refusing: MediaPreviewDocument.stableType)

    await #expect(throws: SettingsError.requestFailed) {
      try await MediaPreviewDocument.write(.previews(.never), to: account)
    }

    #expect(await account.events[MediaPreviewDocument.unstableType] == before)
  }

  @Test(arguments: [false, true])
  func changesRunOneAfterAnother(firstFails: Bool) async throws {
    let account = FakeAccount(
      [MediaPreviewDocument.stableType: "{}"], holdingFirstWrite: true,
      failingFirstWrite: firstFails)
    let writer = MediaPreviewWriter()
    let first = Task { try await writer.write(.previews(.never), to: account) }
    await waitUntil { await account.isHolding }
    let second = Task { try await writer.write(.inviteAvatars(false), to: account) }
    await waitUntil { await writer.accepted == 2 }

    await account.release()
    let firstResult = await first.result
    try await second.value

    var failed = false
    do { try firstResult.get() } catch { failed = true }
    #expect(failed == firstFails)
    #expect(
      try await MediaPreviewDocument.current(in: account)
        == MediaPreviewConfig(
          previews: firstFails ? .always : .never, showsInviteAvatars: false))
  }

  @Test func aHeldValueStaysWithItsAccount() {
    let changed = MediaPreviewConfig(previews: .never)
    var pending = PendingMediaPreview()
    pending.hold(changed, account: "@a:x")
    #expect(pending.resolve(nil, account: "@b:x") == .use(nil))
    #expect(pending.resolve(nil, account: "@a:x") == .use(nil))
    pending.hold(changed, account: "@a:x")
    pending.release()
    #expect(pending.resolve(nil, account: "@a:x") == .use(nil))
  }

  @Test func aHeldValueNeverWinsOverTheServer() {
    let old = MediaPreviewConfig.standard
    let changed = MediaPreviewConfig(previews: .never)
    var pending = PendingMediaPreview()
    pending.hold(changed, account: "@a:x")
    #expect(pending.resolve(old, account: "@a:x") == .askServer(otherwise: changed))
    #expect(pending.answered(nil, asked: changed, account: "@a:x") == changed)
    #expect(pending.answered(changed, asked: changed, account: "@a:x") == changed)
    #expect(pending.answered(old, asked: changed, account: "@a:x") == old)
    #expect(pending.resolve(old, account: "@a:x") == .use(old))
  }

  @Test func theSyncShowingTheValueLetsItGo() {
    let changed = MediaPreviewConfig(previews: .never)
    var pending = PendingMediaPreview()
    pending.hold(changed, account: "@a:x")
    #expect(pending.resolve(changed, account: "@a:x") == .use(changed))
    #expect(pending.resolve(.standard, account: "@a:x") == .use(.standard))
  }

  @Test func onlyTheJoinRulesOfTheProposalMakeARoomPrivate() {
    #expect(TimelineProxy.isPrivate(.invite))
    #expect(TimelineProxy.isPrivate(.knock))
    #expect(TimelineProxy.isPrivate(.restricted(rules: [])))
    #expect(TimelineProxy.isPrivate(.knockRestricted(rules: [])))
    #expect(!TimelineProxy.isPrivate(.public))
    #expect(!TimelineProxy.isPrivate(.private))
    #expect(!TimelineProxy.isPrivate(.custom(repr: "x")))
    #expect(!TimelineProxy.isPrivate(nil))
  }

  @Test func theNotificationServiceFollowsTheStoredPolicyThenTheLastKnown() {
    let off = MediaPreviewConfig(showsInviteAvatars: false)
    #expect(!NotificationContentProxy.showsInviteAvatars(stored: .off, lastKnown: nil))
    #expect(NotificationContentProxy.showsInviteAvatars(stored: .on, lastKnown: off))
    #expect(!NotificationContentProxy.showsInviteAvatars(stored: nil, lastKnown: off))
    #expect(NotificationContentProxy.showsInviteAvatars(stored: nil, lastKnown: nil))
  }

  @Test func onlyAnInvitationLosesItsAvatars() {
    #expect(
      !NotificationContentProxy.loadsAvatars(
        of: .invite(sender: "@bob:example.org"), showsInviteAvatars: false,
        availableMemory: 20 * 1024 * 1024))
    #expect(
      NotificationContentProxy.loadsAvatars(
        of: .invite(sender: "@bob:example.org"), showsInviteAvatars: true,
        availableMemory: 20 * 1024 * 1024))
  }

  @Test(arguments: [(4 * 1024 * 1024, false), (20 * 1024 * 1024, true), (0, true)])
  func noAvatarIsLoadedWhenMemoryIsLow(available: Int, loads: Bool) {
    #expect(
      NotificationContentProxy.loadsAvatars(
        of: .invite(sender: "@bob:example.org"), showsInviteAvatars: true,
        availableMemory: available) == loads)
  }

  @Test func thePeakFootprintCanBeRead() throws {
    #expect(try #require(ProcessMemory.peakFootprint()) > 0)
  }
}

private actor FakeAccount: MediaPreviewAccount {
  struct Refused: Error {}

  private(set) var events: [String: String]
  private(set) var written: [String] = []
  private(set) var isHolding = false
  private let refused: String?
  private var holdsNext: Bool
  private var failsNext: Bool
  private var held: CheckedContinuation<Void, Never>?

  init(
    _ events: [String: String] = [:], refusing: String? = nil, holdingFirstWrite: Bool = false,
    failingFirstWrite: Bool = false
  ) {
    self.events = events
    refused = refusing
    holdsNext = holdingFirstWrite
    failsNext = failingFirstWrite
  }

  func content(ofType type: String) async throws -> String? { events[type] }

  func setContent(_ content: String, ofType type: String) async throws {
    var fails = false
    if holdsNext {
      holdsNext = false
      fails = failsNext
      await withCheckedContinuation { continuation in
        held = continuation
        isHolding = true
      }
    }
    if fails || type == refused { throw Refused() }
    events[type] = content
    written.append(type)
  }

  func release() {
    held?.resume()
    held = nil
  }
}
