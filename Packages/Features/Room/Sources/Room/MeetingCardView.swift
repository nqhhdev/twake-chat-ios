import DesignSystem
import Domain
import SwiftUI

struct MeetingCardView: View {
  enum Join: Equatable {
    case meet(URL)
    case link(URL, host: String)
  }

  let meeting: MeetingCard
  var isPreview = false
  @Environment(\.openURL) private var openURL
  @Environment(MeetCallViewModel.self) private var calls: MeetCallViewModel?

  static func join(_ link: URL?, meetBase: URL?) -> Join? {
    guard let link else { return nil }
    if let meetBase, MeetLink.isSameOrigin(link, base: meetBase) { return .meet(link) }
    return .link(link, host: host(of: link))
  }

  static func host(of link: URL) -> String {
    link.host(percentEncoded: true) ?? link.absoluteString
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        tile
        details
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(meeting.summary())
      .accessibilityIdentifier(A11yIdentifiers.room.meetingCard)
      joinButton
      if let link = meeting.calendarLink {
        hostLink(
          link, host: Self.host(of: link), image: "calendar",
          identifier: A11yIdentifiers.room.meetingCalendar)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var tile: some View {
    let tile = meeting.dayTile()
    return VStack(spacing: 0) {
      Text(verbatim: tile.month)
        .textStyle(TextStyles.labelSmall)
        .foregroundStyle(SurfaceColors.accent)
      Text(verbatim: tile.day)
        .textStyle(TextStyles.bodyMedium)
        .foregroundStyle(SysColors.onSurface)
    }
    .fixedSize()
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(SysColors.surface, in: .rect(cornerRadius: 8))
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: meeting.title)
        .textStyle(TextStyles.bodyMedium)
        .foregroundStyle(SysColors.onSurface)
        .lineLimit(3)
      Text(verbatim: meeting.whenText())
        .textStyle(TextStyles.bodySmall)
        .foregroundStyle(SurfaceColors.secondaryText)
      if let participants = meeting.participantsText {
        Text(verbatim: participants)
          .textStyle(TextStyles.labelSmall)
          .foregroundStyle(SurfaceColors.secondaryText)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var joinButton: some View {
    switch Self.join(meeting.joinLink, meetBase: calls?.baseURL) {
    case .meet(let link):
      Button(localized("Join call"), systemImage: "video") {
        Task { await calls?.join(link) { openURL($0) } }
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
      .disabled(isPreview)
      .accessibilityIdentifier(A11yIdentifiers.room.meetingJoin)
    case .link(let link, let host):
      hostLink(link, host: host, image: "link", identifier: A11yIdentifiers.room.meetingJoin)
    case nil:
      EmptyView()
    }
  }

  private func hostLink(_ link: URL, host: String, image: String, identifier: String) -> some View {
    Button {
      openURL(link)
    } label: {
      Label(host, systemImage: image)
        .textStyle(TextStyles.bodySmall)
        .lineLimit(1)
        .truncationMode(.head)
    }
    .buttonStyle(.borderless)
    .tint(SurfaceColors.accent)
    .disabled(isPreview)
    .accessibilityRemoveTraits(.isButton)
    .accessibilityAddTraits(.isLink)
    .accessibilityIdentifier(identifier)
  }
}
