import SwiftUI
import Testing

@testable import Room

@MainActor
struct CallControlGlyphTests {
  @Test(arguments: ["phone.down.fill", "chevron.down"])
  func theGlyphStaysInsideItsButtonAtTheLargestTextSize(_ name: String) {
    let host = UIHostingController(
      rootView: CallControlGlyph(name: name).environment(\.dynamicTypeSize, .accessibility5))
    let size = host.sizeThatFits(in: CGSize(width: 500, height: 500))
    #expect(size.width <= 44)
    #expect(size.height <= 44)
  }
}
