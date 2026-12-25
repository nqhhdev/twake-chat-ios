import DesignSystem
import Domain
import SwiftUI

/// A message bubble in its sender's group, as Telegram and iMessage show it: the sender's name on the first bubble,
/// the avatar and the tail on the last, 2 pt between bubbles of a group and 8 pt between groups. Swipe it towards the
/// leading edge to reply, double-tap it to send ❤️, long-press it to lift it with the tapbacks and actions, as iMessage.
struct MessageRow: View {
  let message: TimelineMessage
  let position: GroupPosition
  /// Someone else has read up to this message; own messages show a double tick.
  let isRead: Bool
  let bubbleWidth: CGFloat
  let viewModel: RoomViewModel
  var album: AlbumRowModel?
  /// Drawn in the long-press layer: no gestures, no menu.
  var isPreview = false
  /// The room's Meet calls, which tell the call messages to show as cards (#92).
  @Environment(MeetCallViewModel.self) private var calls: MeetCallViewModel?

  /// How far the bubble is dragged for swipe-to-reply.
  @State private var swipe: CGFloat = 0
  @State private var didReachReply = false
  @State private var heartBurst = 0
  @State private var frameBox = FrameBox()

  /// The swipe that triggers a reply, as Telegram's.
  private static let replyThreshold: CGFloat = 56

  var body: some View {
    VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 2) {
      HStack(alignment: .bottom, spacing: RoomMetrics.avatarSpacing) {
        if !message.isOwn {
          // The avatar sits by the last bubble of a group; the others keep its space so the bubbles line up.
          if position.isLast {
            TwakeAvatar(
              name: message.senderName, size: RoomMetrics.avatarSize,
              pictureID: message.senderAvatar?.source,
              load: message.senderAvatar.map { reference in
                { @Sendable [viewModel] in await viewModel.picture(reference) }
              }
            )
            .overlay(alignment: .bottomTrailing) {
              if let dot = viewModel.presenceDot(of: message.senderId) {
                AvatarPresenceDot(
                  dot == .online ? .online : .away, avatarSize: RoomMetrics.avatarSize
                )
                .offset(x: 3, y: 3)
              }
            }
            .task(id: message.senderId) {
              guard !isPreview else { return }
              try? await Task.sleep(for: PresenceStore.visibleSettle)
              guard !Task.isCancelled else { return }
              await viewModel.refreshPresence(of: message.senderId)
            }
          } else {
            Color.clear.frame(width: RoomMetrics.avatarSize, height: 1)
          }
        }
        Group {
          if message.isEmojiOnly, message.reply == nil {
            VStack(alignment: .trailing, spacing: 2) {
              bigEmoji
              bubblelessFailure
            }
          } else if case .sticker = message.body, let media = message.media, message.reply == nil,
            !RoomViewModel.isHiddenGif(message, gifsOff: viewModel.gifsOff)
          {
            VStack(alignment: .trailing, spacing: 2) {
              StickerMessage(
                message: message, media: media, repository: viewModel.media,
                access: viewModel.mediaAccess(to: message),
                show: {
                  guard viewModel.focus == nil else { return }
                  if viewModel.mediaAccess(to: message) == .needsDownload {
                    viewModel.mediaGate.download([message])
                  } else {
                    viewModel.mediaGate.reveal([message])
                  }
                },
                shown: { viewModel.mediaGate.keep(media.source) })
              bubblelessFailure
            }
          } else {
            bubble
          }
        }
        .overlay { HeartBurst(trigger: heartBurst) }
        .simultaneousGesture(
          LongPressGesture(minimumDuration: 0.35).onEnded { _ in showActions() },
          isEnabled: !isPreview
        )
        .modifier(
          MessageRowAccessibility(
            message: message, album: album, isRead: isRead, isPreview: isPreview,
            viewModel: viewModel, showActions: showActions)
        )
        .modifier(SendFailureHost(message: message, viewModel: viewModel, isPreview: isPreview))
      }
      .offset(x: swipe)
      .background(alignment: .trailing) { replyHint }
      .simultaneousGesture(swipeToReply, isEnabled: !isPreview)
      if !message.reactions.isEmpty { reactions }
      if let thread = message.thread, thread.replyCount > 0, viewModel.canOpenThreads, !isPreview {
        ThreadSummaryButton(thread: thread, isOwn: message.isOwn) {
          viewModel.openThread(on: message)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: message.isOwn ? .trailing : .leading)
    .padding(.top, position.isFirst ? 8 : 2)
    .background {
      if !isPreview, message.eventId != nil, viewModel.highlightedEventId == message.eventId {
        RoundedRectangle(cornerRadius: 14).fill(SysColors.primary.opacity(0.14))
          .padding(.horizontal, -RoomMetrics.highlightBleed)
          .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.3), value: viewModel.highlightedEventId)
    .onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      frameBox.frame = $0
    }
    .opacity(!isPreview && viewModel.focus?.message == message ? 0 : 1)
    .sensoryFeedback(.impact(weight: .light), trigger: didReachReply) { _, reached in reached }
  }

  /// Lifts this message into the actions layer (long press, or the accessibility action).
  private func showActions() {
    guard !isPreview, viewModel.focus == nil else { return }
    withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
      viewModel.focus = MessageFocus(
        message: message, position: position, isRead: isRead, album: album,
        frame: frameBox.frame)
    }
  }

  /// The reply arrow that fades and grows in behind the bubble while it is swiped.
  private var replyHint: some View {
    let progress = min(1, -swipe / Self.replyThreshold)
    return Image(systemName: "arrowshape.turn.up.left.circle.fill")
      .font(.system(size: 26))
      .foregroundStyle(SysColors.primary)
      .scaleEffect(0.5 + 0.5 * progress)
      .opacity(progress)
      .padding(.trailing, 4)
  }

  private var swipeToReply: some Gesture {
    DragGesture(minimumDistance: 16)
      .onChanged { value in
        // Only a mostly horizontal swipe towards the leading edge; vertical drags scroll the timeline.
        guard message.eventId != nil,
          abs(value.translation.width) > abs(value.translation.height) * 1.5
        else {
          return
        }
        let dragged = min(0, value.translation.width)
        // Resist past the threshold, as a rubber band.
        swipe =
          dragged < -Self.replyThreshold
          ? -Self.replyThreshold + (dragged + Self.replyThreshold) / 3 : dragged
        let reached = -swipe >= Self.replyThreshold
        if reached != didReachReply { didReachReply = reached }
      }
      .onEnded { _ in
        if didReachReply { viewModel.reply(to: message) }
        didReachReply = false
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) { swipe = 0 }
      }
  }

  /// Emojis alone, large and without a bubble, with the time under them, as iMessage and Telegram show them.
  private var bigEmoji: some View {
    VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 2) {
      if case .text(let text) = message.body {
        Text(text).font(.system(size: 48))
      }
      Text(message.date, format: .dateTime.hour().minute())
        .textStyle(TextStyles.labelSmall)
        .foregroundStyle(SysColors.textSecondary)
    }
    .contentShape(Rectangle())
    .onTapGesture(count: 2) {
      guard !isPreview, message.eventId != nil else { return }
      heartBurst += 1
      Task { await viewModel.toggleReaction("❤️", on: message) }
    }
  }

  @ViewBuilder private var bubblelessFailure: some View {
    if let failure = message.explainedFailure, !isPreview {
      SendFailureButton(message: message, failure: failure, viewModel: viewModel)
        .textStyle(TextStyles.labelSmall)
    }
  }

  private var previewLink: URL? {
    guard message.eventId != nil, message.sendState == .sent, case .text(let text) = message.body
    else { return nil }
    return RoomViewModel.previewLink(in: text)
  }

  private var contentWidth: CGFloat {
    RoomMetrics.contentWidth(bubbleWidth: bubbleWidth, isOwn: message.isOwn)
  }

  /// The bubble hugs its content: `HuggingStack` makes it as wide as its widest part, at most `contentWidth`, so a
  /// short message gets a short bubble and a long one wraps at the cap.
  private var bubble: some View {
    HuggingStack(maxWidth: contentWidth, spacing: 4) {
      if !message.isOwn, position.isFirst {
        Text(message.senderName)
          .textStyle(TextStyles.labelMedium)
          .foregroundStyle(SurfaceColors.accent)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      // An album replies with its first picture, as Twake web sends and shows it.
      let replying = album?.messages.first ?? message
      if let reply = replying.reply {
        HStack(spacing: 6) {
          RoundedRectangle(cornerRadius: 1.5).fill(SysColors.primary).frame(width: 3)
          VStack(alignment: .leading, spacing: 0) {
            Text(reply.senderName).textStyle(TextStyles.labelMedium).foregroundStyle(
              SurfaceColors.accent)
            Text(reply.text ?? "…").textStyle(TextStyles.bodySmall).foregroundStyle(
              SurfaceColors.secondaryText
            )
            .lineLimit(2)
          }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(SysColors.primary.opacity(0.06), in: .rect(cornerRadius: 8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
          guard !isPreview, let target = replying.replyToEventId else { return }
          Task { await viewModel.jump(toEvent: target) }
        }
        .accessibilityAddTraits(replying.replyToEventId == nil ? [] : .isButton)
        .accessibilityHint(
          replying.replyToEventId == nil ? "" : localized("Shows the original message"))
      }
      if let album {
        AlbumGrid(album: album, width: contentWidth, viewModel: viewModel)
        if let message = album.captionMessage, let caption = Self.caption(of: message.body) {
          captionText(caption, of: message)
        }
      } else if let media = message.media {
        MessageMediaView(message: message, media: media, width: contentWidth, viewModel: viewModel)
        if message.voice == nil, let caption = Self.caption(of: message.body) {
          captionText(caption, of: message)
        }
      } else if let poll = message.poll {
        PollView(poll: poll, message: message, viewModel: viewModel)
          .frame(width: contentWidth)
      } else if message.call == .threadRoot {
        // The time each reader sees is their own, as in the Flutter app.
        Text(localized("Meeting started at \(message.date.formatted(.dateTime.hour().minute()))"))
          .textStyle(TextStyles.bodyMedium)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else if let meeting = message.meeting {
        MeetingCardView(meeting: meeting, isPreview: isPreview)
      } else if let link = calls?.link(of: message.call) {
        CallLinkCard(link: link, isPreview: isPreview)
      } else if case .translated(let translated) = viewModel.translation(of: message) {
        TranslatedText(text: translated) { viewModel.showOriginal(message) }
          .tint(SurfaceColors.accent)
      } else {
        let link = previewLink
        MessageBody(
          content: message.body, formatted: message.formatted,
          isDeviceVerified: viewModel.sessionWarning == nil, emotes: viewModel,
          showsEmoteImages: viewModel.mediaGate.allows(message)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(SurfaceColors.accent)
        .opacity(viewModel.translation(of: message) == .translating ? 0.5 : 1)
        .overlay {
          if viewModel.translation(of: message) == .translating { ProgressView() }
        }
        .modifier(MessageTranslationTask(message: message, viewModel: viewModel))
        .modifier(LinkPreviewTask(url: link, viewModel: viewModel))
        if case .unableToDecrypt = message.body, !viewModel.decryptionGaveUp, !isPreview {
          Button {
            Task { await viewModel.retryDecryption() }
          } label: {
            Label(localized("Retry"), systemImage: "arrow.clockwise")
          }
          .buttonStyle(.plain)
        }
        if let link {
          LinkPreviewSlot(
            url: link, width: contentWidth, viewModel: viewModel,
            showsPicture: viewModel.mediaGate.allows(message))
        }
      }
      HStack(spacing: 4) {
        // A deleted message has no text left to call edited.
        if message.isEdited, message.body != .redacted { Text(localized("edited")) }
        Text(message.date, format: .dateTime.hour().minute())
        if let failure = message.explainedFailure, !isPreview {
          SendFailureButton(message: message, failure: failure, viewModel: viewModel)
        } else if message.isOwn, message.sendState.isRecoverable, !isPreview {
          Label(localized("Waiting for network"), systemImage: "clock")
            .accessibilityLabel(localized("Waiting for network"))
        } else if message.isOwn {
          sendStateIcon.animation(
            .spring(response: 0.3, dampingFraction: 0.7), value: isRead)
        }
      }
      .textStyle(TextStyles.labelSmall)
      .foregroundStyle(SurfaceColors.secondaryText)
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .padding(.horizontal, RoomMetrics.bubbleInset)
    .padding(.vertical, RoomMetrics.bubbleVerticalInset)
    .background(
      message.isOwn ? SysColors.primaryContainer : SurfaceColors.incomingBubble,
      in: TwakeBubbleShape(isOwn: message.isOwn, isFirst: position.isFirst, isLast: position.isLast)
    )
    .shadow(color: .black.opacity(message.isOwn ? 0 : 0.10), radius: 1, y: 0.5)
    .onTapGesture(count: 2) {
      // Double-tap sends ❤️, as a tapback; pictures keep the single tap that opens them.
      guard !isPreview, message.media == nil, message.eventId != nil else { return }
      heartBurst += 1
      Task { await viewModel.toggleReaction("❤️", on: message) }
    }
    .sensoryFeedback(.impact(weight: .medium), trigger: heartBurst)
  }

  static func captionBody(_ caption: String, of message: TimelineMessage) -> MessageBody {
    MessageBody(
      content: .text(caption), formatted: message.formatted ?? AttributedString(caption))
  }

  private func captionText(_ caption: String, of message: TimelineMessage) -> some View {
    var text = Self.captionBody(caption, of: message)
    text.emotes = viewModel
    text.showsEmoteImages = viewModel.mediaGate.allows(message)
    return
      text
      .tint(SurfaceColors.accent)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

  static func caption(of body: TimelineMessage.Body) -> String? {
    body.mediaCaption
  }

  /// Sending, sent and failed swap with the symbol replace effect; once someone has read the message, a second
  /// check slides in and both turn `primary`, as the Flutter chat's double tick.
  @ViewBuilder private var sendStateIcon: some View {
    if message.sendState == .sent, isRead {
      HStack(spacing: -7) {
        Image(systemName: "checkmark")
        Image(systemName: "checkmark").transition(.move(edge: .leading).combined(with: .opacity))
      }
      .foregroundStyle(SysColors.primary)
      .accessibilityLabel(localized("Read"))
    } else {
      let symbol =
        switch message.sendState {
        case .sent: "checkmark"
        case .sending, .failed(isRecoverable: true): "clock"
        case .failed(isRecoverable: false): "exclamationmark.circle"
        }
      Image(systemName: symbol)
        .foregroundStyle(
          message.sendState == .failed(isRecoverable: false)
            ? SysColors.error : SurfaceColors.secondaryText
        )
        .contentTransition(.symbolEffect(.replace))
        .animation(.default, value: message.sendState)
    }
  }

  /// Reaction chips: a new one pops in, a count rolls to its new value, and the user's own are highlighted.
  private var reactions: some View {
    WrappingStack(spacing: 4, alignsTrailing: message.isOwn) {
      ForEach(message.reactions) { reaction in
        Button {
          Task { await viewModel.toggleReaction(reaction.key, on: message) }
        } label: {
          HStack(spacing: 3) {
            if reaction.key.hasPrefix("mxc://") {
              Group {
                if reaction.includesOwn || viewModel.mediaGate.showsByPolicy {
                  EmoteImage(source: reaction.key, viewModel: viewModel, side: 18)
                } else {
                  Image(systemName: "eye.slash")
                }
              }
              .accessibilityLabel(localized("Emote"))
            } else {
              Text(reaction.key)
            }
            Text(verbatim: "\(reaction.count)")
              .contentTransition(.numericText(value: Double(reaction.count)))
          }
          .textStyle(TextStyles.labelMedium)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(
            reaction.includesOwn ? SysColors.primaryContainer : SysColors.surface, in: Capsule()
          )
          .overlay(
            Capsule().strokeBorder(
              SysColors.primary.opacity(reaction.includesOwn ? 0.5 : 0), lineWidth: 1)
          )
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
          Button(localized("See who reacted"), systemImage: "person.2") {
            viewModel.showReactors(reaction)
          }
        }
        .transition(.scale(scale: 0.3).combined(with: .opacity))
        .sensoryFeedback(.selection, trigger: reaction.includesOwn)
      }
    }
    .animation(.spring(response: 0.3, dampingFraction: 0.6), value: message.reactions)
    .frame(
      maxWidth: RoomMetrics.reactionsWidth(bubbleWidth: bubbleWidth, isOwn: message.isOwn),
      alignment: message.isOwn ? .trailing : .leading
    )
    .padding(.leading, message.isOwn ? 0 : RoomMetrics.avatarColumn)
    .allowsHitTesting(!isPreview)
  }

}

/// The heart that bursts out of a bubble when it is double-tapped: it grows, rises and fades.
struct HeartBurst: View {
  let trigger: Int

  var body: some View {
    Image(systemName: "heart.fill")
      .font(.system(size: 44))
      .foregroundStyle(.pink)
      .keyframeAnimator(initialValue: Burst(), trigger: trigger) { content, burst in
        content.scaleEffect(burst.scale).offset(y: burst.rise).opacity(burst.opacity)
      } keyframes: { _ in
        KeyframeTrack(\.scale) {
          SpringKeyframe(1.3, duration: 0.25, spring: .bouncy)
          LinearKeyframe(1.0, duration: 0.15)
          LinearKeyframe(0.8, duration: 0.3)
        }
        KeyframeTrack(\.rise) {
          LinearKeyframe(0, duration: 0.35)
          CubicKeyframe(-30, duration: 0.35)
        }
        KeyframeTrack(\.opacity) {
          LinearKeyframe(1, duration: 0.05)
          LinearKeyframe(1, duration: 0.4)
          LinearKeyframe(0, duration: 0.25)
        }
      }
      .allowsHitTesting(false)
  }

  struct Burst {
    var scale: CGFloat = 0.2
    var rise: CGFloat = 0
    var opacity: Double = 0
  }
}

/// A button that shrinks a little while pressed and springs back.
struct PressScaleButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.88 : 1)
      .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
  }
}
