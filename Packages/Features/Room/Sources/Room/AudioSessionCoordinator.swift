import AVFoundation
import Domain

@MainActor
public protocol AudioSessionDevice: AnyObject {
  var category: AVAudioSession.Category { get }
  var mode: AVAudioSession.Mode { get }
  var categoryOptions: AVAudioSession.CategoryOptions { get }
  var outputRoute: CallOutputRoute { get }
  func setCategory(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions) throws
  func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
  func useRoute(_ route: CallOutputRoute)
}

public final class SystemAudioSession: AudioSessionDevice {
  private var session: AVAudioSession { AVAudioSession.sharedInstance() }

  public init() {}

  public var category: AVAudioSession.Category { session.category }
  public var mode: AVAudioSession.Mode { session.mode }
  public var categoryOptions: AVAudioSession.CategoryOptions { session.categoryOptions }

  public var outputRoute: CallOutputRoute {
    CallOutputRoute.matching(portTypes: session.currentRoute.outputs.map(\.portType.rawValue))
  }

  public func setCategory(
    _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
    options: AVAudioSession.CategoryOptions
  ) throws {
    try session.setCategory(category, mode: mode, options: options)
  }

  public func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
    try session.setActive(active, options: options)
  }

  public func useRoute(_ route: CallOutputRoute) {
    switch route {
    case .speaker:
      try? session.setPreferredInput(nil)
      try? session.overrideOutputAudioPort(.speaker)
    case .earpiece:
      try? session.setPreferredInput(nil)
      try? session.overrideOutputAudioPort(.none)
    case .bluetooth:
      try? session.overrideOutputAudioPort(.none)
      let input = session.availableInputs?.first {
        CallOutputRoute.matching(portTypes: [$0.portType.rawValue]) == .bluetooth
      }
      try? session.setPreferredInput(input)
    }
  }
}

@MainActor
public final class AudioSessionCoordinator {
  private struct Snapshot {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions
  }

  private let session: any AudioSessionDevice
  private var appCall = false
  private var systemCall = false
  private var recordingPreempted: (@MainActor () -> Void)?
  private var playbackPreempted: (@MainActor () -> Void)?
  private var beforePlayback: Snapshot?
  public private(set) var isCallAudioActive = false

  public init(session: any AudioSessionDevice) {
    self.session = session
  }

  public var isInCall: Bool { appCall || systemCall }
  var isRecording: Bool { recordingPreempted != nil }
  public var outputRoute: CallOutputRoute { session.outputRoute }

  public func useRoute(_ route: CallOutputRoute) {
    session.useRoute(route)
  }

  public func holdCall() {
    appCall = true
    preemptForCall()
  }

  public func releaseCall() {
    guard appCall else { return }
    appCall = false
    deactivateAfterCall()
  }

  public func configureSystemCall(video: Bool) {
    systemCall = true
    preemptForCall()
    let plan = CallAudioPlan(video: video)
    var options: AVAudioSession.CategoryOptions = [.allowBluetoothA2DP]
    if plan.usesSpeaker { options.insert(.defaultToSpeaker) }
    try? session.setCategory(
      .playAndRecord, mode: plan.video ? .videoChat : .voiceChat, options: options)
  }

  public func releaseSystemCall() {
    guard systemCall else { return }
    systemCall = false
    deactivateAfterCall()
  }

  public func systemActivated() {
    isCallAudioActive = true
  }

  public func systemDeactivated() {
    isCallAudioActive = false
  }

  func beginRecording(preempted: @escaping @MainActor () -> Void) -> Bool {
    guard !isInCall else { return false }
    stopPlayback()
    do {
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true, options: [])
    } catch {
      return false
    }
    recordingPreempted = preempted
    return true
  }

  func endRecording() {
    guard recordingPreempted != nil else { return }
    recordingPreempted = nil
    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
  }

  func beginPlayback(preempted: @escaping @MainActor () -> Void) -> Bool {
    guard !isInCall, recordingPreempted == nil else { return false }
    if let other = playbackPreempted {
      playbackPreempted = nil
      other()
      playbackPreempted = preempted
      return true
    }
    beforePlayback = Snapshot(
      category: session.category, mode: session.mode, options: session.categoryOptions)
    playbackPreempted = preempted
    try? session.setCategory(.playback, mode: .default, options: [])
    try? session.setActive(true, options: [])
    return true
  }

  func endPlayback() {
    guard playbackPreempted != nil else { return }
    playbackPreempted = nil
    guard let before = beforePlayback else { return }
    beforePlayback = nil
    try? session.setCategory(before.category, mode: before.mode, options: before.options)
    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
  }

  private func stopPlayback() {
    let preempted = playbackPreempted
    endPlayback()
    preempted?()
  }

  private func preemptForCall() {
    let playback = playbackPreempted
    let recording = recordingPreempted
    playbackPreempted = nil
    recordingPreempted = nil
    beforePlayback = nil
    playback?()
    recording?()
  }

  private func deactivateAfterCall() {
    guard !isInCall else { return }
    isCallAudioActive = false
    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
  }
}
