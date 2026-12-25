import DesignSystem
import SwiftUI
import Testing

@testable import ChatList

struct CallMarkColorTests {
  private func luminance(_ argb: UInt32) -> Double {
    func channel(_ shift: UInt32) -> Double {
      let value = Double((argb >> shift) & 0xFF) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
  }

  @Test(arguments: [ColorScheme.light, .dark])
  @MainActor func theCallMarkStandsOutFromTheList(scheme: ColorScheme) {
    let mark = luminance(ChatListRow.callMark.argb(for: scheme))
    for background in [SysColors.background, SysColors.surface] {
      let other = luminance(background.argb(for: scheme))
      #expect((max(mark, other) + 0.05) / (min(mark, other) + 0.05) >= 3)
    }
  }
}
