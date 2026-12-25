import DesignSystem
import Domain
import DomainTestSupport
import Foundation
import RoomTestSupport
import SwiftUI
import Testing
import UIKit

@testable import Room

@MainActor
@Suite(.serialized)
struct ComposerLockTests {
  private func setAutomation(_ isOn: Bool) throws {
    let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
    let library = try #require(dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW))
    let symbol = try #require(dlsym(library, "_AXSSetAutomationEnabled"))
    typealias Setter = @convention(c) (Int32) -> Void
    unsafeBitCast(symbol, to: Setter.self)(isOn ? 1 : 0)
  }

  private func element(
    _ identifier: String, in object: NSObject, seen: inout [ObjectIdentifier: NSObject]
  ) -> NSObject? {
    guard seen.updateValue(object, forKey: ObjectIdentifier(object)) == nil else { return nil }
    let selector = NSSelectorFromString("accessibilityIdentifier")
    if object.responds(to: selector),
      object.perform(selector)?.takeUnretainedValue() as? String == identifier
    {
      return object
    }
    var children = (object.accessibilityElements as? [NSObject]) ?? []
    if children.isEmpty {
      let count = object.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
      }
    }
    children += (object as? UIView)?.subviews ?? []
    for child in children {
      if let found = element(identifier, in: child, seen: &seen) { return found }
    }
    return nil
  }

  @Test(arguments: [false, true])
  func theSendButtonIsDisabledWhileTheAppIsLocked(isLocked: Bool) async throws {
    try setAutomation(true)
    defer { try? setAutomation(false) }
    let viewModel = RoomViewModel(
      roomId: "!r", roomName: "Team", repository: FakeTimelineRepository(),
      media: FakeMediaRepository())
    viewModel.draft = "hello"
    let composer = ComposerView(viewModel: viewModel)
      .environment(CallCenter())
      .environment(\.isAppLocked, isLocked)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    window.rootViewController = UIHostingController(rootView: composer)
    window.isHidden = false
    defer { window.isHidden = true }
    var send: NSObject?

    await waitUntil {
      try? await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      var seen: [ObjectIdentifier: NSObject] = [:]
      send = element(A11yIdentifiers.room.send, in: window, seen: &seen)
      return send != nil
    }

    #expect(send?.accessibilityTraits.contains(.notEnabled) == isLocked)
  }
}
