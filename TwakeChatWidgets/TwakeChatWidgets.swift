import AppShared
import SwiftUI
import WidgetKit

@main
struct TwakeChatWidgets: WidgetBundle {
  var body: some Widget {
    UnreadWidget()
    FavouritesWidget()
  }
}

struct SnapshotEntry: TimelineEntry {
  let date: Date
  let content: WidgetContent?
}

struct SnapshotProvider: TimelineProvider {
  static let refresh: TimeInterval = 15 * 60

  func placeholder(in context: Context) -> SnapshotEntry {
    SnapshotEntry(date: .now, content: nil)
  }

  func getSnapshot(in context: Context, completion: @escaping @Sendable (SnapshotEntry) -> Void) {
    completion(entry())
  }

  func getTimeline(
    in context: Context, completion: @escaping @Sendable (Timeline<SnapshotEntry>) -> Void
  ) {
    let entry = entry()
    completion(
      Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(Self.refresh))))
  }

  private func entry() -> SnapshotEntry {
    let badges = AccountBadges.inAppGroup()
    return SnapshotEntry(
      date: .now,
      content: WidgetContent(
        snapshot: WidgetSnapshotStore.inAppGroup()?.load(),
        appLockIsOn: SharedAppLock.inAppGroup().isEnabled,
        showsPreviews: WidgetPreviewSetting.inAppGroup().isEnabled,
        count: { badges?.recorded(for: $0) }))
  }
}

struct UnreadWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "app.twake.ios.chat.widgets.unread", provider: SnapshotProvider()) {
      UnreadView(content: $0.content)
        .containerBackground(.background, for: .widget)
    }
    .configurationDisplayName("Unread chats")
    .description("The number of unread messages and the latest unread chats.")
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular])
  }
}

struct FavouritesWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(
      kind: "app.twake.ios.chat.widgets.favourites", provider: SnapshotProvider()
    ) {
      FavouritesView(content: $0.content)
        .containerBackground(.background, for: .widget)
    }
    .configurationDisplayName("Favourites")
    .description("Open your favourite chats.")
    .supportedFamilies([.systemMedium])
  }
}
