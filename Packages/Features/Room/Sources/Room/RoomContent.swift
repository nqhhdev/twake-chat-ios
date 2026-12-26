import DesignSystem
import Domain
import Foundation
import Observation
import SwiftUI

/// Makes a timeline of one kind of message of a room, for a chat details tab.
public typealias ContentTimeline = @MainActor (RoomContentKind) -> any TimelineRepository

/// The pictures the viewer opens on, and which one first.
struct OpenedPictures: Identifiable {
  let pictures: [MediaReference]
  let index: Int
  var id: Int { index }
}

/// One message on a chat details tab; on the Links tab, with the message's first link.
public struct RoomContentEntry: Identifiable, Equatable, Sendable {
  /// The timeline item's id.
  public let id: String
  public let message: TimelineMessage
  public let link: URL?
}

/// The entries of one month, as Photos and the Flutter tabs group them.
public struct RoomContentMonth: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let entries: [RoomContentEntry]
}

/// A chat details tab (Flutter `chat_details_tab_mixin`): the room's pictures and videos, files, or messages with a
/// link, newest first. It follows a timeline of only that kind of message and loads older pages while its end is on
/// screen, as a filtered page can hold none.
@MainActor @Observable
public final class RoomContentViewModel {
  public let kind: RoomContentKind
  /// Newest first.
  public private(set) var entries: [RoomContentEntry] = []
  public private(set) var reachedStart = false
  public private(set) var isPaused = false
  public private(set) var failed = false
  public private(set) var errorMessage: String?
  public private(set) var hidesUncheckedGifs = false
  @ObservationIgnored private var isGifRuleUnknown = false
  @ObservationIgnored private var hasGifAnswer = false

  @ObservationIgnored private let repository: any TimelineRepository
  @ObservationIgnored let media: any MediaRepository
  @ObservationIgnored var mediaGate = MediaGate()
  @ObservationIgnored private var isOpen = false
  @ObservationIgnored private var items: [TimelineItem] = []
  @ObservationIgnored private var gifsOff = true
  @ObservationIgnored private var isLoadingOlder = false
  @ObservationIgnored private var listStart = ListStart()
  @ObservationIgnored var pagePause: Duration = .milliseconds(250)

  public init(
    kind: RoomContentKind, repository: any TimelineRepository, media: any MediaRepository
  ) {
    self.kind = kind
    self.repository = repository
    self.media = media
  }

  /// Opens the messages of this kind and follows them until the calling task ends; then closes them.
  public func start() async {
    let items: AsyncStream<[TimelineItem]>
    do {
      items = try await repository.open()
    } catch {
      failed = true
      return
    }
    isOpen = true
    let previews = Task { [mediaGate, repository] in
      await mediaGate.follow(joinRuleOf: repository)
    }
    defer { previews.cancel() }
    let network = Task { [mediaGate] in await mediaGate.followNetwork() }
    defer { network.cancel() }
    let rule = Task { [weak self, repository] in
      let changes = await repository.gifRuleChanges()
      await self?.loadGifRule()
      for await _ in changes { await self?.loadGifRule() }
    }
    defer { rule.cancel() }
    var askedForOlderPage = false
    for await list in items {
      self.items = list
      show()
      reachedStart = listStart.note(list, reachedStart: reachedStart)
      if !askedForOlderPage, !reachedStart, !list.isEmpty {
        askedForOlderPage = true
        _ = await loadOlder()
      }
    }
    isOpen = false
    await repository.close()
  }

  func loadGifRule() async {
    if !hasGifAnswer, let remembered = await repository.rememberedGifRule(), !hasGifAnswer {
      gifsOff = !remembered
      show()
    }
    let enabled = await repository.gifsEnabled()
    hasGifAnswer = true
    gifsOff = enabled != true
    isGifRuleUnknown = enabled == nil
    show()
  }

  private func show() {
    entries = Self.entries(in: items, kind: kind, gifsOff: gifsOff)
    hidesUncheckedGifs =
      isGifRuleUnknown && entries.count < Self.entries(in: items, kind: kind).count
  }

  public func loadOlderWhileVisible() async {
    var shown = entries.count
    var unshown = 0
    while !reachedStart, !failed, !isPaused, !Task.isCancelled {
      if isOpen, !isLoadingOlder {
        guard await loadOlder() else {
          isPaused = true
          return
        }
        unshown += 1
      }
      try? await Task.sleep(for: pagePause)
      if entries.count != shown {
        shown = entries.count
        unshown = 0
      }
      if unshown >= HistoryLoading.maxUnshownPages { isPaused = true }
    }
  }

  public func resumeLoadingOlder() {
    isPaused = false
  }

  /// Loads one older page; `false` only when the page failed. Before the timeline is open, it does nothing.
  @discardableResult
  func loadOlder() async -> Bool {
    guard isOpen, !isLoadingOlder, !reachedStart else { return true }
    isLoadingOlder = true
    defer { isLoadingOlder = false }
    do {
      if try await repository.loadOlder() { reachedStart = true }
      return true
    } catch {
      return false
    }
  }

  /// The entries by month, newest first.
  public var months: [RoomContentMonth] {
    var months: [RoomContentMonth] = []
    let calendar = Calendar.current
    for entry in entries {
      let parts = calendar.dateComponents([.year, .month], from: entry.message.date)
      let id = "\(parts.year ?? 0)-\(parts.month ?? 0)"
      if let last = months.last, last.id == id {
        months[months.count - 1] = RoomContentMonth(
          id: id, title: last.title, entries: last.entries + [entry])
      } else {
        let title = entry.message.date.formatted(.dateTime.month(.wide).year())
        months.append(RoomContentMonth(id: id, title: title, entries: [entry]))
      }
    }
    return months
  }

  /// The pictures of the Media tab, for the full-screen viewer; videos play on their own.
  var pictures: [RoomContentEntry] {
    entries.filter {
      if case .image = $0.message.body { !isBlurred($0) && !isHeld($0) } else { false }
    }
  }

  func isPending(_ entry: RoomContentEntry) -> Bool {
    mediaGate.access(of: entry.message, gifsOff: false) == .pending
  }

  func isBlurred(_ entry: RoomContentEntry) -> Bool {
    !mediaGate.access(of: entry.message, gifsOff: false).isPermitted
  }

  func isHeld(_ entry: RoomContentEntry) -> Bool {
    mediaGate.access(of: entry.message, gifsOff: false) == .needsDownload
  }

  /// Downloads an entry's file; `nil`, with an error message, when it fails.
  func file(of entry: RoomContentEntry) async -> DownloadedMedia? {
    guard let reference = entry.message.media, !Task.isCancelled else { return nil }
    errorMessage = nil
    do {
      let file = try await media.file(
        reference, filename: RoomViewModel.fileName(of: entry.message))
      if Task.isCancelled { return nil }
      return file
    } catch {
      if Task.isCancelled { return nil }
      errorMessage = localized("Could not download the file.")
      return nil
    }
  }

  /// The messages of `kind` in a timeline, newest first, as the Flutter tabs pick them: pictures and videos with
  /// their media, files, and text with a web link.
  static func entries(in items: [TimelineItem], kind: RoomContentKind, gifsOff: Bool = false)
    -> [RoomContentEntry]
  {
    items.reversed().compactMap { item in
      guard case .message(let message) = item.kind,
        !RoomViewModel.isHiddenGif(message, gifsOff: gifsOff)
      else { return nil }
      switch (kind, message.body) {
      case (.media, .image), (.media, .video), (.files, .file):
        guard message.media != nil else { return nil }
        return RoomContentEntry(id: item.id, message: message, link: nil)
      case (.links, .text(let text)), (.links, .notice(let text)), (.links, .emote(let text)):
        return firstLink(in: message.linkSource(text)).map {
          RoomContentEntry(id: item.id, message: message, link: $0)
        }
      default:
        return nil
      }
    }
  }

  /// The first web link in a text (Flutter `firstValidUrl`), or `nil`.
  static func firstLink(in text: String, cache: MessageTextCache = .shared) -> URL? {
    cache.link(in: text)
  }
}

extension RoomContentKind {
  var title: String {
    switch self {
    case .media: localized("Media")
    case .files: localized("Files")
    case .links: localized("Links")
    case .text: localized("Messages")
    }
  }

  var systemImage: String {
    switch self {
    case .media: "photo.on.rectangle"
    case .files: "doc"
    case .links: "link"
    case .text: "text.bubble"
    }
  }

  var emptyText: String {
    switch self {
    case .media: localized("No pictures or videos")
    case .files: localized("No files")
    case .links: localized("No links")
    case .text: localized("No messages")
    }
  }
}

/// A chat details tab: pictures and videos in a square grid, as Photos shows them, files and links as a list; each
/// grouped by month. A picture opens full screen, a video plays, a file downloads to share, a link opens in Safari.
struct RoomContentScreen: View {
  /// Kept as state: the details page makes a new tab model each time it draws its destination.
  @State private var viewModel: RoomContentViewModel
  @State private var viewer: OpenedPictures?
  @State private var video: DownloadedFile?
  @State private var downloaded: DownloadedFile?
  @State private var downloading: String?
  @State private var downloadTask: Task<Void, Never>?
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase

  init(viewModel: RoomContentViewModel) {
    _viewModel = State(initialValue: viewModel)
  }

  var body: some View {
    content
      .background(SysColors.background)
      .navigationTitle(viewModel.kind.title)
      .navigationBarTitleDisplayMode(.inline)
      .task { await viewModel.start() }
      .fullScreenCover(item: $viewer) { opened in
        ImageViewer(
          pictures: opened.pictures, startIndex: opened.index, repository: viewModel.media,
          title: viewModel.kind.title,
          preloadsNeighbours: viewModel.mediaGate.network.downloadsMedia,
          mayCopy: { picture in viewModel.pictures.contains { $0.message.media == picture } })
      }
      .fullScreenCover(item: playedVideo) { file in VideoPlayerScreen(url: file.url) }
      .onChange(of: viewModel.mediaGate.showsByPolicy) { _, shows in
        if !shows { viewer = nil }
      }
      .sheet(item: sharedDownload) { file in ShareSheetLink(url: file.url) }
  }

  @ViewBuilder private var content: some View {
    if viewModel.hidesUncheckedGifs {
      HiddenGifNotice(reason: .unchecked, retry: { Task { await viewModel.loadGifRule() } })
        .padding(.top, 8)
    }
    if viewModel.failed {
      ContentUnavailableView(
        localized("Could not load this chat"), systemImage: "exclamationmark.triangle")
    } else if viewModel.entries.isEmpty, viewModel.reachedStart {
      ContentUnavailableView(viewModel.kind.emptyText, systemImage: viewModel.kind.systemImage)
    } else if viewModel.kind == .media {
      mediaGrid
    } else {
      list
    }
  }

  /// Keeps loading older pages while it is on screen.
  @ViewBuilder private var loadingMore: some View {
    if !viewModel.reachedStart {
      if viewModel.isPaused {
        Button(localized("Load more")) { viewModel.resumeLoadingOlder() }
          .buttonStyle(.bordered)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 16)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity)
          .padding(.vertical, 16)
          .task(id: scenePhase == .background) {
            if scenePhase != .background { await viewModel.loadOlderWhileVisible() }
          }
      }
    }
  }

  private var mediaGrid: some View {
    ScrollView {
      // Lazy, so the loader at the end only runs when the grid is scrolled near it.
      LazyVStack(spacing: 0) {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 96), spacing: 2)], spacing: 2,
          pinnedViews: [.sectionHeaders]
        ) {
          ForEach(viewModel.months) { month in
            Section {
              ForEach(month.entries) { entry in mediaCell(entry) }
            } header: {
              Text(month.title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.bar)
            }
          }
        }
        loadingMore
      }
    }
  }

  private func mediaCell(_ entry: RoomContentEntry) -> some View {
    Button {
      open(entry)
    } label: {
      Color.clear
        .aspectRatio(1, contentMode: .fit)
        .overlay {
          if let reference = entry.message.media {
            if viewModel.isPending(entry) {
              PendingMediaView()
            } else if viewModel.isBlurred(entry) {
              HiddenMediaView(
                media: reference, label: HiddenMediaView.label(of: entry.message.body))
            } else if viewModel.isHeld(entry) {
              HiddenMediaView(
                media: reference, label: HiddenMediaView.downloadLabel(of: entry.message.body),
                downloadSize: RoomViewModel.sizeText(reference.size), isDownload: true)
            } else {
              RemoteImage(
                media: reference, size: CGSize(width: 160, height: 160),
                repository: viewModel.media,
                onLoaded: { viewModel.mediaGate.keep(reference.source) })
            }
          }
        }
        .clipped()
        .overlay(alignment: .bottomLeading) {
          if case .video = entry.message.body, !viewModel.isBlurred(entry) {
            Image(systemName: downloading == entry.id ? "hourglass" : "video.fill")
              .font(.caption)
              .foregroundStyle(.white)
              .shadow(radius: 2)
              .padding(6)
          }
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(cellLabel(of: entry))
    .accessibilityValue(entry.message.date.formatted(date: .abbreviated, time: .shortened))
  }

  private var list: some View {
    List {
      ForEach(viewModel.months) { month in
        Section(month.title) {
          ForEach(month.entries) { entry in
            if viewModel.kind == .links { linkRow(entry) } else { fileRow(entry) }
          }
        }
      }
      if let message = viewModel.errorMessage {
        Text(message).foregroundStyle(SysColors.error)
      }
      loadingMore.listRowBackground(Color.clear)
    }
  }

  private func fileRow(_ entry: RoomContentEntry) -> some View {
    Button {
      open(entry)
    } label: {
      HStack(spacing: 12) {
        ZStack {
          RoundedRectangle(cornerRadius: 8).fill(SysColors.primary.opacity(0.12))
          if downloading == entry.id {
            ProgressView()
          } else {
            Image(systemName: "doc.fill").foregroundStyle(SysColors.primary)
          }
        }
        .frame(width: 40, height: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text(RoomViewModel.fileName(of: entry.message)).lineLimit(2)
          Text(detail(of: entry))
            .font(.footnote)
            .foregroundStyle(SysColors.textSecondary)
            .lineLimit(1)
        }
      }
    }
    .foregroundStyle(SysColors.onSurface)
    .disabled(downloading != nil)
  }

  private func linkRow(_ entry: RoomContentEntry) -> some View {
    Button {
      if let link = entry.link { openURL(link) }
    } label: {
      HStack(spacing: 12) {
        ZStack {
          RoundedRectangle(cornerRadius: 8).fill(SysColors.primary.opacity(0.12))
          Image(systemName: "link").foregroundStyle(SysColors.primary)
        }
        .frame(width: 40, height: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text(entry.link?.host() ?? "").font(.headline).lineLimit(1)
          Text(entry.link?.absoluteString ?? "")
            .font(.subheadline)
            .foregroundStyle(SysColors.primary)
            .lineLimit(2)
          Text(detail(of: entry))
            .font(.footnote)
            .foregroundStyle(SysColors.textSecondary)
            .lineLimit(1)
        }
      }
    }
    .foregroundStyle(SysColors.onSurface)
    .contextMenu {
      if let link = entry.link {
        Button(localized("Copy link"), systemImage: "doc.on.doc") {
          UIPasteboard.general.url = link
        }
        ShareLink(item: link)
      }
    }
  }

  /// "Alice · 12 Nov" or, for a file, its size first.
  private func detail(of entry: RoomContentEntry) -> String {
    var parts: [String] = []
    if viewModel.kind == .files, let size = RoomViewModel.sizeText(entry.message.media?.size) {
      parts.append(size)
    }
    parts.append(entry.message.senderName)
    parts.append(entry.message.date.formatted(.dateTime.day().month(.abbreviated)))
    return parts.joined(separator: " · ")
  }

  private func cellLabel(of entry: RoomContentEntry) -> String {
    if viewModel.isHeld(entry) {
      return [
        HiddenMediaView.downloadLabel(of: entry.message.body),
        RoomViewModel.sizeText(entry.message.media?.size),
      ].compactMap { $0 }.joined(separator: ", ")
    }
    return isVideo(entry) ? localized("Video") : localized("Picture")
  }

  private func isVideo(_ entry: RoomContentEntry) -> Bool {
    if case .video = entry.message.body { true } else { false }
  }

  private var playedVideo: Binding<DownloadedFile?> {
    Binding(
      get: { video },
      set: { newValue in
        if newValue == nil { video?.file.discard() }
        video = newValue
      })
  }

  private var sharedDownload: Binding<DownloadedFile?> {
    Binding(
      get: { downloaded },
      set: { newValue in
        if newValue == nil { downloaded?.file.discard() }
        downloaded = newValue
      })
  }

  private func open(_ entry: RoomContentEntry) {
    if viewModel.isPending(entry) { return }
    if viewModel.isBlurred(entry) {
      viewModel.mediaGate.reveal([entry.message])
      return
    }
    if viewModel.isHeld(entry) {
      viewModel.mediaGate.download([entry.message])
      return
    }
    switch entry.message.body {
    case .image:
      // The viewer gets the pictures loaded so far: older pages keep coming while it is open.
      let pictures = viewModel.pictures
      guard let index = pictures.firstIndex(where: { $0.id == entry.id }) else { return }
      viewer = OpenedPictures(pictures: pictures.compactMap(\.message.media), index: index)
    case .video, .file:
      if downloading == entry.id {
        downloadTask?.cancel()
        downloading = nil
        return
      }
      guard downloading == nil else { return }
      downloading = entry.id
      downloadTask = Task {
        defer {
          downloading = nil
          downloadTask = nil
        }
        guard let file = await viewModel.file(of: entry), !Task.isCancelled else { return }
        if isVideo(entry) {
          video = DownloadedFile(file: file)
        } else {
          downloaded = DownloadedFile(file: file)
        }
      }
    default:
      break
    }
  }
}
