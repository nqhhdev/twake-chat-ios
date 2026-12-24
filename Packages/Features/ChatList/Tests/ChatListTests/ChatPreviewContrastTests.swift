import DesignSystem
import Foundation
import SwiftUI
import Testing

@testable import ChatList

@MainActor
struct ChatPreviewContrastTests {
  private func luminance(_ argb: UInt32) -> Double {
    let channels = [16, 8, 0].map { shift in
      let value = Double((argb >> shift) & 0xFF) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
  }

  private func contrast(_ text: ColorToken, on bubble: ColorToken, _ scheme: ColorScheme) -> Double
  {
    let pair = [luminance(text.argb(for: scheme)), luminance(bubble.argb(for: scheme))].sorted()
    return (pair[1] + 0.05) / (pair[0] + 0.05)
  }

  @Test(arguments: [ColorScheme.light, .dark])
  func everyBubbleTextIsReadable(_ scheme: ColorScheme) {
    let incoming = ChatPreview.bubbleColor(isOwn: false)
    for bubble in [incoming, ChatPreview.bubbleColor(isOwn: true)] {
      for isPlaceholder in [false, true] {
        let text = ChatPreview.textColor(isPlaceholder: isPlaceholder)
        #expect(contrast(text, on: bubble, scheme) >= 4.5)
      }
    }
    #expect(contrast(ChatPreview.senderColor, on: incoming, scheme) >= 4.5)
  }
}
