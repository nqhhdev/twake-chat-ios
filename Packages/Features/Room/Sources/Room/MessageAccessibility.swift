import Domain
import SwiftUI

enum NamedMessageAction: Hashable {
  case react
  case menu(MessageActionKind)

  var kind: MessageActionKind? {
    if case .menu(let kind) = self { kind } else { nil }
  }

  static func list(for context: MessageActionContext) -> [NamedMessageAction] {
    var list = MessageActionPages.all(context).map(NamedMessageAction.menu)
    if context.isSent {
      list.insert(.react, at: list.first == .menu(.reply) ? 1 : 0)
    }
    return list
  }

  static func isOffered(
    voiceOver: Bool, switchControl: Bool, isPreview: Bool, isSelecting: Bool, isFocused: Bool
  ) -> Bool {
    (voiceOver || switchControl) && !isPreview && !isSelecting && !isFocused
  }
}

extension RoomViewModel {
  var composerText: String {
    get { draft }
    set {
      if newValue != draft {
        typedEdits += 1
        readerEngaged()
      }
      draft = newValue
    }
  }

  func perform(
    named action: NamedMessageAction, on message: TimelineMessage, album: AlbumRowModel?
  ) {
    let present = presentMessage(message)
    switch action {
    case .react: actionRequest = .react(present)
    case .menu(.delete): actionRequest = .delete(present)
    case .menu(let kind):
      let media = presentMedia(of: message, album: album)
      if let request = perform(kind, on: present, media: media) { actionRequest = request }
    }
  }
}

struct MessageSpokenDetail: Equatable {
  enum ID: String, CaseIterable {
    case sender, time, edited, delivery, reactions

    var label: String {
      switch self {
      case .sender: localized("Sender")
      case .time: localized("Time")
      case .edited: localized("Edited")
      case .delivery: localized("Delivery")
      case .reactions: localized("Reactions")
      }
    }
  }

  let id: ID
  let value: String

  static func list(for message: TimelineMessage, isRead: Bool) -> [MessageSpokenDetail] {
    var list = [
      MessageSpokenDetail(id: .sender, value: message.senderName),
      MessageSpokenDetail(
        id: .time, value: message.date.formatted(date: .abbreviated, time: .shortened)),
    ]
    if message.isEdited, message.body != .redacted {
      list.append(MessageSpokenDetail(id: .edited, value: localized("Yes")))
    }
    if message.isOwn, message.body != .redacted {
      list.append(MessageSpokenDetail(id: .delivery, value: delivery(of: message, isRead: isRead)))
    }
    if !message.reactions.isEmpty {
      let reactions = message.reactions.map { reaction in
        let key = reaction.key.hasPrefix("mxc://") ? localized("Emote") : reaction.key
        return "\(key) \(reaction.count)"
      }
      list.append(MessageSpokenDetail(id: .reactions, value: reactions.joined(separator: ", ")))
    }
    return list
  }

  private static func delivery(of message: TimelineMessage, isRead: Bool) -> String {
    if message.explainedFailure != nil { return localized("Not sent") }
    return switch message.sendState {
    case .sent: isRead ? localized("Read") : localized("Sent")
    case .sending: localized("Sending")
    case .failed(isRecoverable: true): localized("Waiting for network")
    case .failed(isRecoverable: false): localized("Not sent")
    }
  }
}

struct MessageRowAccessibility: ViewModifier {
  let message: TimelineMessage
  let album: AlbumRowModel?
  let isRead: Bool
  let isPreview: Bool
  let viewModel: RoomViewModel
  let showActions: () -> Void
  @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverRunning
  @Environment(\.accessibilitySwitchControlEnabled) private var isSwitchControlRunning

  private var offersNamedActions: Bool {
    NamedMessageAction.isOffered(
      voiceOver: isVoiceOverRunning, switchControl: isSwitchControlRunning, isPreview: isPreview,
      isSelecting: viewModel.isSelectingMessages, isFocused: viewModel.focus != nil)
  }

  func body(content: Content) -> some View {
    let details =
      isVoiceOverRunning && !isPreview
      ? MessageSpokenDetail.list(for: message, isRead: isRead) : []
    content
      .accessibilityActions {
        if offersNamedActions {
          ForEach(NamedMessageAction.list(for: context), id: \.self) { action in
            Button(title(action)) {
              viewModel.perform(named: action, on: message, album: album)
            }
          }
        }
        Button(localized("Message actions")) { showActions() }
      }
      .modifier(SpokenDetail(id: .sender, details: details))
      .modifier(SpokenDetail(id: .time, details: details))
      .modifier(SpokenDetail(id: .edited, details: details))
      .modifier(SpokenDetail(id: .delivery, details: details))
      .modifier(SpokenDetail(id: .reactions, details: details))
  }

  private var media: [TimelineMessage] {
    (album?.messages ?? [message]).filter { $0.body != .redacted }
  }

  private var context: MessageActionContext {
    viewModel.menuContext(for: message, media: media)
  }

  private func title(_ action: NamedMessageAction) -> String {
    switch action {
    case .react: localized("React…")
    case .menu(let kind): viewModel.actionTitle(kind, of: message)
    }
  }
}

private struct SpokenDetail: ViewModifier {
  let id: MessageSpokenDetail.ID
  let details: [MessageSpokenDetail]

  func body(content: Content) -> some View {
    content.accessibilityCustomContent(
      AccessibilityCustomContentKey(Text(id.label), id: id.rawValue),
      details.first { $0.id == id }.map { Text($0.value) })
  }
}
