import SwiftUI
import UIKit

@MainActor
final class ChatSurface {
  weak var view: UIView?

  var isCovered: Bool {
    guard let view, let window = view.window else { return true }
    var top = window.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    guard let content = top?.view else { return true }
    return !view.isDescendant(of: content)
  }
}

@MainActor
final class AnnouncementGate {
  var isActive = false
  var isLocked = false
  let surface = ChatSurface()
  private let chat: String
  private let audio: AudioSessionCoordinator
  private let voicePlayer: VoiceMessagePlayer
  private let isShowingActions: @MainActor () -> Bool
  private let speakers: AnnouncementSpeakers

  init(
    chat: String, audio: AudioSessionCoordinator, voicePlayer: VoiceMessagePlayer,
    speakers: AnnouncementSpeakers = .shared,
    isShowingActions: @escaping @MainActor () -> Bool
  ) {
    self.chat = chat
    self.audio = audio
    self.voicePlayer = voicePlayer
    self.speakers = speakers
    self.isShowingActions = isShowingActions
  }

  var canSpeak: Bool {
    isEligible && speakers.first(in: chat) === self
  }

  fileprivate var isEligible: Bool {
    isActive
      && !isLocked
      && !audio.isInCall
      && !audio.isRecording
      && !voicePlayer.isActive
      && !isShowingActions()
      && !surface.isCovered
  }

  func join() {
    speakers.join(self, in: chat)
  }

  func leave() {
    speakers.leave(self)
  }
}

@MainActor
final class AnnouncementSpeakers {
  static let shared = AnnouncementSpeakers()

  private struct Member {
    weak var gate: AnnouncementGate?
    let chat: String
  }

  private var members: [Member] = []

  func join(_ gate: AnnouncementGate, in chat: String) {
    leave(gate)
    members.append(Member(gate: gate, chat: chat))
  }

  func leave(_ gate: AnnouncementGate) {
    members.removeAll { $0.gate == nil || $0.gate === gate }
  }

  func first(in chat: String) -> AnnouncementGate? {
    members.lazy.filter { $0.chat == chat }.compactMap(\.gate).first { $0.isEligible }
  }
}

struct ChatSurfaceProbe: UIViewRepresentable {
  let surface: ChatSurface

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = false
    surface.view = view
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    surface.view = view
  }
}
