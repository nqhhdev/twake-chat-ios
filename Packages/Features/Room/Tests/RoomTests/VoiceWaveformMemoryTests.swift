import Domain
import Testing
import UIKit

@testable import Room

@MainActor
struct VoiceWaveformMemoryTests {
  @Test func aMemoryWarningEmptiesTheWaveforms() {
    let center = NotificationCenter()
    let cache = VoiceWaveformCache()
    let observer = VoiceWaveformMemory.follow(cache, notifications: center)
    defer { center.removeObserver(observer) }
    _ = cache.heights(seed: "a", waveform: [0.1, 0.5])
    #expect(cache.count == 1)

    center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)

    #expect(cache.count == 0)
  }
}
