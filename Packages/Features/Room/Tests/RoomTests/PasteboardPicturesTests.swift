import Testing
import UIKit

@testable import Room

@MainActor
struct PasteboardPicturesTests {
  final class Contents {
    var hasImages = false
  }

  @Test(arguments: [
    UIPasteboard.changedNotification, UIApplication.didBecomeActiveNotification,
  ])
  func aPictureCopiedLaterIsFollowed(name: Notification.Name) {
    let notifications = NotificationCenter()
    let contents = Contents()
    let pictures = PasteboardPictures(notifications: notifications) { contents.hasImages }
    contents.hasImages = true
    notifications.post(name: name, object: nil)
    #expect(!pictures.hasPictures)
    contents.hasImages = false
    pictures.follow()
    pictures.follow()
    #expect(!pictures.hasPictures)
    contents.hasImages = true
    notifications.post(name: name, object: nil)
    #expect(pictures.hasPictures)
    contents.hasImages = false
    notifications.post(name: name, object: nil)
    #expect(!pictures.hasPictures)
  }
}
