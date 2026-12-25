import DesignSystem
import Domain
import SwiftUI

struct CallRowContext {
  let calls: RoomCallViewModel
  let title: String
  let isDirect: Bool
  let isArchived: Bool
  var newestRingAt: Date? = nil

  @MainActor func isLive(_ call: TimelineCall) -> Bool {
    calls.isLive(ringSentAt: call.date, newestRingAt: newestRingAt)
  }

  @MainActor func showsJoin(_ call: TimelineCall) -> Bool {
    !isArchived && isLive(call) && calls.canJoinFromTimeline
  }
}

extension EnvironmentValues {
  @Entry var callRowContext: CallRowContext?
}

struct CallRowText: Equatable {
  let title: String
  let status: String?
  let symbol: String

  init(call: TimelineCall, isLive: Bool, isDirect: Bool) {
    title =
      switch (call.isOwn, call.media) {
      case (true, .voice): localized("You started a voice call")
      case (true, .video): localized("You started a video call")
      case (true, nil): localized("You started a call")
      case (false, .voice): localized("\(call.senderName) started a voice call")
      case (false, .video): localized("\(call.senderName) started a video call")
      case (false, nil): localized("\(call.senderName) started a call")
      }
    symbol = call.media == .voice ? "phone.fill" : "video.fill"
    status =
      if isLive {
        localized("Call in progress")
      } else if call.isDeclinedByOwnUser {
        localized("You declined the call")
      } else if call.isDeclinedByOthers, call.isOwn, isDirect {
        localized("Call declined")
      } else {
        nil
      }
  }
}

struct CallRow: View {
  let call: TimelineCall

  @Environment(\.callRowContext) private var context

  private var isLive: Bool {
    context?.isLive(call) == true
  }

  var body: some View {
    let text = CallRowText(call: call, isLive: isLive, isDirect: context?.isDirect ?? false)
    VStack(spacing: 6) {
      summary(text)
      if let context, context.showsJoin(call) {
        Button(localized("Join")) {
          Task { await context.calls.open(title: context.title) }
        }
        .buttonStyle(.borderedProminent)
        .tint(.green)
        .controlSize(.small)
        .disabled(context.calls.isOpening)
      }
    }
    .padding(.horizontal, RoomMetrics.capsuleInset)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity)
  }

  private func summary(_ text: CallRowText) -> some View {
    let time = call.date.formatted(date: .omitted, time: .shortened)
    return VStack(spacing: 2) {
      Label {
        Text(verbatim: text.title)
      } icon: {
        Image(systemName: text.symbol).accessibilityHidden(true)
      }
      .textStyle(TextStyles.bodySmall)
      .foregroundStyle(SysColors.onSurface)
      Text(verbatim: [text.status, time].compactMap(\.self).joined(separator: " · "))
        .textStyle(TextStyles.bodySmall)
        .foregroundStyle(SysColors.textSecondary)
    }
    .multilineTextAlignment(.center)
    .accessibilityElement(children: .combine)
  }
}
