import Domain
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

  @Test func aChangedValueIsKeptUntilTheStoreAgrees() {
    let old = MediaPreviewConfig.standard
    let first = MediaPreviewConfig(previews: .never)
    let second = MediaPreviewConfig(previews: .privateChats)
    let other = MediaPreviewConfig(showsInviteAvatars: false)
    var pending = PendingMediaPreview()
    pending.hold(first, over: [old])
    #expect(pending.resolve(old) == first)
    pending.hold(second, over: [old, first])
    #expect(pending.resolve(first) == second)
    #expect(pending.resolve(nil) == second)
    #expect(pending.resolve(second) == second)
    #expect(pending.resolve(other) == other)
    #expect(pending.resolve(old) == old)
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
        of: .invite(sender: "@bob:example.org"), showsInviteAvatars: false))
    #expect(
      NotificationContentProxy.loadsAvatars(
        of: .invite(sender: "@bob:example.org"), showsInviteAvatars: true))
  }
}

private actor FakeAccount: MediaPreviewAccount {
  struct Refused: Error {}

  private(set) var events: [String: String]
  private(set) var written: [String] = []
  private let refused: String?

  init(_ events: [String: String] = [:], refusing: String? = nil) {
    self.events = events
    refused = refusing
  }

  func content(ofType type: String) async throws -> String? { events[type] }

  func setContent(_ content: String, ofType type: String) async throws {
    if type == refused { throw Refused() }
    events[type] = content
    written.append(type)
  }
}
