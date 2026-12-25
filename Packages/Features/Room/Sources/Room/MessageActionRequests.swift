import Domain
import SwiftUI

struct MessageActionRequests: ViewModifier {
  let viewModel: RoomViewModel
  let forward: ([TimelineMessage]) -> Void
  let report: (TimelineMessage) -> Void
  let block: (TimelineMessage) -> Void
  @State private var sheet: Sheet?
  @State private var deleting: TimelineMessage?

  private enum Sheet: Identifiable {
    case selectText(AttributedString)
    case react(TimelineMessage)

    var id: String {
      switch self {
      case .selectText: "selectText"
      case .react: "react"
      }
    }
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: viewModel.actionRequest) { _, request in
        guard let request else { return }
        viewModel.actionRequest = nil
        handle(request)
      }
      .alert(
        deleting?.eventId == nil
          ? localized("Delete this message?") : localized("Delete this message for everyone?"),
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { message in
        Button(localized("Cancel"), role: .cancel) {}
        Button(localized("Delete"), role: .destructive) {
          Task { await viewModel.delete(message) }
        }
      }
      .sheet(item: $sheet) { sheet in
        switch sheet {
        case .selectText(let text): SelectTextSheet(text: text)
        case .react(let message):
          MoreReactionsSheet(recents: viewModel.recentReactionKeys) { key in
            self.sheet = nil
            Task { await viewModel.toggleReaction(key, on: message) }
          }
        }
      }
  }

  private func handle(_ request: MessageActionRequest) {
    switch request {
    case .forward(let messages): forward(messages)
    case .report(let message): report(message)
    case .block(let message): block(message)
    case .delete(let message): deleting = message
    case .react(let message): sheet = .react(message)
    case .selectText(let message):
      sheet = MessageBody.selectableText(of: message.body, formatted: message.formatted)
        .map(Sheet.selectText)
    }
  }
}
