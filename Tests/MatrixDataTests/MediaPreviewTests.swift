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

  @Test func withoutAccountDataTheLastKnownPolicyStays() {
    let lastKnown = MediaPreviewConfig(previews: .never, showsInviteAvatars: false)
    #expect(
      MediaPreviewProxy.config(previews: nil, avatars: nil, lastKnown: lastKnown) == lastKnown)
  }

  @Test func anUnsetFieldOfTheAccountDataIsTheSdkDefault() {
    let lastKnown = MediaPreviewConfig(previews: .never, showsInviteAvatars: false)
    #expect(
      MediaPreviewProxy.config(previews: .private, avatars: nil, lastKnown: lastKnown)
        == MediaPreviewConfig(previews: .privateChats, showsInviteAvatars: true))
    #expect(
      MediaPreviewProxy.config(previews: nil, avatars: .off, lastKnown: lastKnown)
        == MediaPreviewConfig(previews: .always, showsInviteAvatars: false))
  }

  @Test(arguments: MediaPreviews.allCases)
  func everyChoiceReadsBackAsItself(previews: MediaPreviews) {
    #expect(MediaPreviewProxy.previews(MediaPreviewProxy.policy(previews)) == previews)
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
