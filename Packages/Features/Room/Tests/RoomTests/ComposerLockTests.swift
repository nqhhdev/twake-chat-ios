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

  private func elements(in object: NSObject, seen: inout [ObjectIdentifier: NSObject]) -> [NSObject]
  {
    guard seen.updateValue(object, forKey: ObjectIdentifier(object)) == nil else { return [] }
    var children = (object.accessibilityElements as? [NSObject]) ?? []
    if children.isEmpty {
      let count = object.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
      }
    }
    children += (object as? UIView)?.subviews ?? []
    var found = [object]
    for child in children {
      found += elements(in: child, seen: &seen)
    }
    return found
  }

  private func identifier(of object: NSObject) -> String? {
    let selector = NSSelectorFromString("accessibilityIdentifier")
    guard object.responds(to: selector) else { return nil }
    return object.perform(selector)?.takeUnretainedValue() as? String
  }

  @Test(arguments: [false, true])
  func theSendButtonIsDisabledWhileTheAppIsLocked(isLocked: Bool) async throws {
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
    var seenOnScreen: [String] = []

    await waitUntil {
      try? setAutomation(true)
      try? await Task.sleep(for: .milliseconds(20))
      window.layoutIfNeeded()
      var seen: [ObjectIdentifier: NSObject] = [:]
      let all = elements(in: window, seen: &seen)
      send = all.first {
        identifier(of: $0) == A11yIdentifiers.room.send || $0.accessibilityLabel == "Send message"
      }
      seenOnScreen = all.compactMap { identifier(of: $0) ?? $0.accessibilityLabel }
      return send != nil
    }

    #expect(send != nil, "on screen: \(seenOnScreen)")
    #expect(send?.accessibilityTraits.contains(.notEnabled) == isLocked)
  }
}
