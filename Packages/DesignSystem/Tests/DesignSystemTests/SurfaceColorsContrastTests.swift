import DesignSystem
import Foundation
import SwiftUI
import Testing

struct SurfaceColorsContrastTests {
  private typealias Channels = [Double]

  private func channels(_ argb: UInt32) -> Channels {
    [16, 8, 0].map { Double((argb >> $0) & 0xFF) / 255 }
  }

  private func blend(
    _ top: ColorToken, _ opacity: Double, over base: Channels, _ scheme: ColorScheme
  )
    -> Channels
  {
    zip(channels(top.argb(for: scheme)), base).map { $0 * opacity + $1 * (1 - opacity) }
  }

  private func luminance(_ channels: Channels) -> Double {
    let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
  }

  private func contrast(_ text: ColorToken, on background: Channels, _ scheme: ColorScheme)
    -> Double
  {
    let pair = [luminance(channels(text.argb(for: scheme))), luminance(background)].sorted()
    return (pair[1] + 0.05) / (pair[0] + 0.05)
  }

  private func backgrounds(_ scheme: ColorScheme) -> [Channels] {
    let bubble = channels(SurfaceColors.incomingBubble.argb(for: scheme))
    return [
      bubble,
      blend(SysColors.surface, 0.7, over: bubble, scheme),
      blend(SysColors.primary, 0.06, over: bubble, scheme),
      channels(SysColors.primaryContainer.argb(for: scheme)),
      channels(SysColors.surface.argb(for: scheme)),
      channels(SurfaceColors.listRow.argb(for: scheme)),
    ]
  }

  @Test(arguments: [ColorScheme.light, .dark])
  func bodyAndSecondaryTextAreReadable(_ scheme: ColorScheme) {
    for background in backgrounds(scheme) {
      #expect(contrast(SysColors.onSurface, on: background, scheme) >= 4.5)
      #expect(contrast(SurfaceColors.secondaryText, on: background, scheme) >= 4.5)
    }
  }

  @Test func accentTextIsReadableInDark() {
    for background in backgrounds(.dark) {
      #expect(contrast(SurfaceColors.accent, on: background, .dark) >= 4.5)
    }
  }

  @Test func theSendStateIconIsReadableOnTheOwnBubbleInDark() {
    let bubble = channels(SysColors.primaryContainer.dark)
    #expect(contrast(SurfaceColors.secondaryText, on: bubble, .dark) >= 4.5)
  }

  @Test func theThreadSummaryIsReadableInDark() {
    let capsule = channels(SysColors.surface.dark)
    #expect(contrast(SurfaceColors.secondaryText, on: capsule, .dark) >= 4.5)
    #expect(contrast(SurfaceColors.accent, on: capsule, .dark) >= 4.5)
  }

  @Test func theTintedButtonLabelIsReadableOnItsFillInDark() {
    let bubble = channels(SurfaceColors.incomingBubble.dark)
    let fill = blend(SurfaceColors.tintedButton, 0.25, over: bubble, .dark)
    #expect(contrast(SurfaceColors.tintedButton, on: fill, .dark) >= 4.5)
  }

  @Test func theUnplayedWaveformShowsOnTheDarkBubble() {
    let bubble = channels(SurfaceColors.incomingBubble.dark)
    #expect(contrast(SurfaceColors.waveformRest, on: bubble, .dark) >= 3)
  }

  @Test func lightColoursStayAsBefore() {
    #expect(SurfaceColors.incomingBubble.light == 0xFFFF_FFFF)
    #expect(SurfaceColors.listRow.light == 0xFFFF_FFFF)
    #expect(SurfaceColors.secondaryText.light == 0xFF5C_6268)
    #expect(SurfaceColors.accent.light == 0xFF0A_84FF)
    #expect(SurfaceColors.tintedButton.light == 0xFF0A_84FF)
    #expect(SurfaceColors.waveformRest.light == 0xFFAE_AEC0)
  }
}
