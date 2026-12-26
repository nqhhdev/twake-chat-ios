import Foundation

public struct VoiceWaveformDisplay: Equatable, Sendable {
  public static func render(
    waveform: [Float],
    seed: String,
    count: Int = 28,
    resample: (_ count: Int) -> [Float]
  ) -> [Double] {
    if !waveform.isEmpty {
      let sampled = resample(count)
      if !sampled.isEmpty {
        return sampled.map { 0.15 + Double($0) * 0.85 }
      }
    }
    return placeholder(count: count, seed: seed)
  }

  public static func placeholder(count: Int, seed: String) -> [Double] {
    var state = fnv1a(seed.utf8)
    return (0..<count).map { _ in
      state = state &* 6_364_136_223_846_793_005 &+ 1
      return 0.25 + Double(state >> 33 % 1000) / 1000 * 0.75
    }
  }

  public static func fnv1a<Bytes: Sequence>(_ bytes: Bytes) -> UInt64 where Bytes.Element == UInt8 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in bytes {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return hash
  }

  public static func amplitudeScale(
    isPlaying: Bool,
    reduceMotion: Bool,
    time: TimeInterval,
    index: Int
  ) -> Double {
    guard isPlaying, !reduceMotion else { return 1 }
    return 0.85 + 0.15 * sin(time * 8 + Double(index))
  }
}

public final class VoiceWaveformCache: @unchecked Sendable {
  public static let shared = VoiceWaveformCache()
  public static let limit = 500

  private let lock = NSLock()
  private var values: [String: [Double]] = [:]
  private var resamples = 0

  public init() {}

  public var resampleCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return resamples
  }

  public var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return values.count
  }

  public func removeAll() {
    lock.lock()
    defer { lock.unlock() }
    values = [:]
  }

  public func heights(seed: String, waveform: [Float], count: Int = 28) -> [Double] {
    let key = Self.cacheKey(seed: seed, waveform: waveform, count: count)
    lock.lock()
    defer { lock.unlock() }
    if let cached = values[key] { return cached }
    let made = VoiceWaveformDisplay.render(waveform: waveform, seed: seed, count: count) {
      barCount in
      resamples += 1
      return TimelineMessage.Voice(duration: nil, waveform: waveform).bars(barCount)
    }
    if values.count >= Self.limit { values = [:] }
    values[key] = made
    return made
  }

  private static func cacheKey(seed: String, waveform: [Float], count: Int) -> String {
    var stamp = UInt64(waveform.count)
    for sample in waveform {
      stamp = stamp &* 1_099_511_628_211 &+ UInt64(bitPattern: Int64(sample.bitPattern))
    }
    return "\(count)|\(seed)|\(stamp)"
  }
}
