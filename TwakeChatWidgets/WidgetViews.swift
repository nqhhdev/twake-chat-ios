import AppShared
import SwiftUI
import UIKit
import WidgetKit

struct UnreadView: View {
  @Environment(\.widgetFamily) private var family
  let content: WidgetContent?

  var body: some View {
    switch family {
    case .accessoryCircular:
      UnreadBadge(count: content?.unreadTotal)
    case .systemSmall:
      rooms(limit: 2)
        .widgetURL(content?.unread.first?.link.url)
    default:
      rooms(limit: WidgetSnapshot.maximumRooms)
    }
  }

  @ViewBuilder private func rooms(limit: Int) -> some View {
    if let content {
      VStack(alignment: .leading, spacing: 6) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Text(content.unreadTotal, format: .number)
            .font(.title.bold())
            .widgetAccentable()
          Text("unread")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(content.unreadTotal) unread messages"))
        if content.unread.isEmpty {
          if !content.isLocked, content.unreadTotal == 0 {
            Text("No unread chats")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        } else {
          ViewThatFits(in: .vertical) {
            ForEach(WidgetContent.listLengths(upTo: limit), id: \.self) {
              list(Array(content.unread.prefix($0)))
            }
          }
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    } else {
      EmptyWidgetView()
    }
  }

  private func list(_ items: [WidgetContent.Item]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(items) { item in
        if let url = item.link.url, family != .systemSmall {
          Link(destination: url) { RoomRow(room: item.room, showsPicture: true) }
        } else {
          RoomRow(room: item.room, showsPicture: false)
        }
      }
    }
  }
}

struct RoomRow: View {
  let room: WidgetSnapshot.Room
  let showsPicture: Bool

  var body: some View {
    HStack(spacing: 6) {
      if showsPicture {
        RoomPicture(room: room)
          .frame(width: 24, height: 24)
      }
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: room.name)
          .font(.caption.weight(.semibold))
          .privacySensitive()
        if let preview = room.preview {
          Text(verbatim: preview)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .privacySensitive()
        }
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      if room.unread > 0 {
        Text(room.unread, format: .number)
          .font(.caption2.bold())
          .foregroundStyle(.tint)
          .widgetAccentable()
          .accessibilityLabel(Text("\(room.unread) unread messages"))
      }
    }
    .accessibilityElement(children: .combine)
  }
}

struct RoomPicture: View {
  let room: WidgetSnapshot.Room

  var body: some View {
    Group {
      if let image = room.avatar.flatMap(UIImage.init(data:)) {
        Image(uiImage: image)
          .resizable()
          .widgetAccentedRenderingMode(.desaturated)
          .scaledToFill()
      } else {
        ZStack {
          Circle().fill(.quaternary)
          Text(verbatim: String(room.name.prefix(1)).uppercased())
            .font(.caption.weight(.semibold))
            .minimumScaleFactor(0.5)
        }
      }
    }
    .clipShape(.circle)
    .privacySensitive()
    .accessibilityHidden(true)
  }
}

struct UnreadBadge: View {
  let count: Int?

  var body: some View {
    ZStack {
      AccessoryWidgetBackground()
      VStack(spacing: 0) {
        Image(systemName: "message.fill")
          .font(.caption)
        if let count {
          Text(count, format: .number)
            .font(.headline)
            .minimumScaleFactor(0.5)
            .lineLimit(1)
        }
      }
      .widgetAccentable()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      count.map { Text("\($0) unread messages") } ?? Text("Open Twake Chat"))
  }
}

struct FavouritesView: View {
  let content: WidgetContent?

  private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

  var body: some View {
    if let content, !content.favourites.isEmpty {
      LazyVGrid(columns: columns, spacing: 8) {
        ForEach(content.favourites) { item in
          if let url = item.link.url {
            Link(destination: url) { tile(item.room) }
          }
        }
      }
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    } else if content?.isLocked == true {
      Text("Favourites are hidden while App Lock is on.")
        .font(.caption)
        .multilineTextAlignment(.center)
    } else if content != nil {
      Text("No favourite chats")
        .font(.caption)
        .foregroundStyle(.secondary)
    } else {
      EmptyWidgetView()
    }
  }

  private func tile(_ room: WidgetSnapshot.Room) -> some View {
    VStack(spacing: 2) {
      RoomPicture(room: room)
        .frame(width: 40, height: 40)
        .overlay(alignment: .topTrailing) {
          if room.unread > 0 {
            Circle().fill(.tint)
              .frame(width: 10, height: 10)
              .widgetAccentable()
          }
        }
      Text(verbatim: room.name)
        .font(.caption2)
        .lineLimit(1)
        .privacySensitive()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: room.name))
    .accessibilityValue(value(of: room))
  }

  private func value(of room: WidgetSnapshot.Room) -> Text {
    room.unread > 0 ? Text("\(room.unread) unread messages") : Text(verbatim: "")
  }
}

struct EmptyWidgetView: View {
  var body: some View {
    VStack(spacing: 6) {
      Image(systemName: "message")
        .font(.title2)
        .widgetAccentable()
      Text("Open Twake Chat")
        .font(.caption)
        .multilineTextAlignment(.center)
    }
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .combine)
  }
}
