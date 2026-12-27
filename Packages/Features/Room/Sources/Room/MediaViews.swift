import DesignSystem
import Domain
import QuickLook
import SwiftUI

/// The media of a message inside its bubble, as the Flutter chat shows it: pictures, videos and stickers as a
/// thumbnail at their aspect ratio (a tap opens a picture full screen), voice messages and files as a row with the name
/// and size (a tap downloads the file and offers to open or share it).
struct MessageMediaView: View {
  let message: TimelineMessage
  let media: MediaReference
  let width: CGFloat
  let viewModel: RoomViewModel

  @State private var isViewerShown = false
  @State private var retry = PictureRetry()
  @State private var downloaded: DownloadedFile?
  @State private var isDownloading = false
  @State private var downloadTask: Task<Void, Never>?
  @State private var video: DownloadedFile?
  /// A downloaded file shown in Quick Look (PDF, documents, pictures), which also offers Share and Save to Files.
  @State private var previewFile: DownloadedMedia?

  var body: some View {
    ZStack { accessible }
      .onChange(of: viewModel.mediaAccess(to: message)) { _, access in
        if access != .shown { closeOpened() }
      }
  }

  private func closeOpened() {
    isViewerShown = false
    cancelDownload()
    playedVideo.wrappedValue = nil
  }

  @ViewBuilder private var accessible: some View {
    switch viewModel.mediaAccess(to: message) {
    case .hiddenGif:
      HiddenGifNotice(
        reason: viewModel.hiddenGifReason,
        retry: { Task { await viewModel.loadGifsAvailability() } })
    case .blurred:
      hidden
    case .needsDownload:
      held
    case .pending:
      PendingMediaView()
        .frame(width: thumbnailSize.width, height: thumbnailSize.height)
        .clipShape(.rect(cornerRadius: 12))
    case .shown:
      content
    }
  }

  private var held: some View {
    let size = thumbnailSize
    return Button {
      guard viewModel.focus == nil else { return }
      viewModel.mediaGate.download([message])
    } label: {
      HiddenMediaView(
        media: media, label: HiddenMediaView.downloadLabel(of: message.body),
        downloadSize: RoomViewModel.sizeText(media.size), isDownload: true
      )
      .frame(width: size.width, height: size.height)
      .clipShape(.rect(cornerRadius: 12))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var hidden: some View {
    let size = thumbnailSize
    return Button {
      guard viewModel.focus == nil else { return }
      viewModel.mediaGate.reveal([message])
    } label: {
      HiddenMediaView(media: media, label: HiddenMediaView.label(of: message.body))
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 12))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder private var content: some View {
    switch message.body {
    case .image, .sticker, .video:
      thumbnail
    case .audio:
      AudioMessageRow(message: message, viewModel: viewModel)
    default:
      fileRow
    }
  }

  /// `MessageStyle` caps a picture at the bubble width and 300 pt tall; without a size it is square.
  private var thumbnailSize: CGSize {
    let ratio = media.aspectRatio ?? 1
    let height = min(300, width * ratio)
    return CGSize(width: min(width, height / ratio), height: height)
  }

  /// The user's own picture, sent in the last minutes. The SDK keeps what it uploaded, so the picture shows from that
  /// copy at once; the server's thumbnail of a new upload took over a minute on a slow server, with a blank tile.
  static func accessibilityLabel(
    of body: TimelineMessage.Body, formatted: AttributedString? = nil
  ) -> String {
    if let formatted, formatted.hasSpoiler, body.mediaCaption != nil {
      let caption = MessageBody.spoken(formatted)
      if case .video = body { return localized("Video: \(caption)") }
      return caption
    }
    return switch body {
    case .image(let caption?) where !caption.trimmingCharacters(in: .whitespaces).isEmpty:
      caption
    case .video(let caption?) where !caption.trimmingCharacters(in: .whitespaces).isEmpty:
      localized("Video: \(caption)")
    case .video: localized("Video")
    case .sticker(let text): localized("Sticker \(text)")
    default: localized("Picture")
    }
  }

  static func wasJustSent(_ message: TimelineMessage, now: Date = Date()) -> Bool {
    guard message.isOwn, case .image = message.body else { return false }
    return now.timeIntervalSince(message.date) < 600
  }

  /// A button rather than a tap gesture, so a long press still reaches the bubble's message menu.
  private var thumbnail: some View {
    let size = thumbnailSize
    return Button {
      // The finger lifting after a long press must not open the picture under the actions layer.
      guard viewModel.focus == nil else { return }
      if case .video = message.body {
        viewModel.readerEngaged()
        if downloadTask != nil {
          cancelDownload()
        } else {
          playVideo()
        }
      } else if retry.tap() == .open {
        viewModel.readerEngaged()
        isViewerShown = true
      }
    } label: {
      RemoteImage(
        media: media, size: size, repository: viewModel.media,
        prefersOriginal: Self.wasJustSent(message), retry: retriesPicture ? $retry : nil,
        onLoaded: { viewModel.mediaGate.keep(media.source) }
      )
      .frame(width: size.width, height: size.height)
      .clipShape(.rect(cornerRadius: 12))
      .overlay {
        if message.sendState == .sending {
          UploadProgressRing(progress: message.uploadProgress)
        } else if case .video = message.body {
          if isDownloading {
            VStack(spacing: 8) {
              ProgressView().tint(.white).controlSize(.large)
              if let size = RoomViewModel.sizeText(media.size) {
                Text(size).textStyle(TextStyles.labelSmall).foregroundStyle(.white)
              }
            }
          } else {
            Image(systemName: "play.circle.fill")
              .font(.system(size: 44))
              .foregroundStyle(.white.opacity(0.9))
          }
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      retriesPicture && retry.hasFailed
        ? localized("Picture failed to load")
        : Self.accessibilityLabel(of: message.body, formatted: message.formatted)
    )
    .accessibilityHint(
      retriesPicture && retry.hasFailed ? localized("Double-tap to retry") : ""
    )
    .accessibilityActions {
      if downloadTask != nil {
        Button(localized("Cancel")) { cancelDownload() }
      }
    }
    .fullScreenCover(item: playedVideo) { file in VideoPlayerScreen(url: file.url) }
    .fullScreenCover(isPresented: $isViewerShown) {
      ImageViewer(
        pictures: [media], startIndex: 0, repository: viewModel.media, title: message.senderName,
        mayCopy: { _ in viewModel.mayCopyPicture(message) })
    }
    .sheet(item: sharedDownload) { file in ShareSheetLink(url: file.url) }
  }

  private var retriesPicture: Bool {
    if case .video = message.body { false } else { true }
  }

  private var isAudio: Bool {
    if case .audio = message.body { true } else { false }
  }

  private var fileRow: some View {
    Button {
      guard viewModel.focus == nil else { return }
      viewModel.readerEngaged()
      if downloadTask != nil {
        cancelDownload()
      } else {
        download()
      }
    } label: {
      HStack(spacing: 12) {
        ZStack {
          Circle().fill(SysColors.primary).frame(width: 40, height: 40)
          if message.sendState == .sending {
            UploadProgressRing(progress: message.uploadProgress, diameter: 30, lineWidth: 3)
          } else if isDownloading {
            ProgressView().tint(.white)
          } else {
            Image(systemName: isAudio ? "waveform" : "doc.fill")
              .foregroundStyle(.white)
          }
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(RoomViewModel.fileName(of: message))
            .textStyle(TextStyles.bodyMedium)
            .foregroundStyle(SysColors.onSurface)
            .lineLimit(2)
          if let size = RoomViewModel.sizeText(media.size) {
            Text(size).textStyle(TextStyles.labelSmall).foregroundStyle(SurfaceColors.secondaryText)
          }
        }
      }
    }
    .buttonStyle(.plain)
    .accessibilityActions {
      if downloadTask != nil {
        Button(localized("Cancel")) { cancelDownload() }
      }
    }
    .quickLookPreview(
      Binding(
        get: { previewFile?.url },
        set: { newValue in
          if newValue == nil, let file = previewFile { viewModel.releaseDownloaded(file) }
          if newValue == nil { previewFile = nil }
        }
      )
    )
    .sheet(item: sharedDownload) { file in ShareSheetLink(url: file.url) }
  }

  private func playVideo() {
    downloadTask = Task {
      isDownloading = true
      defer {
        isDownloading = false
        downloadTask = nil
      }
      let file = await viewModel.file(of: message)
      guard !Task.isCancelled, let file else { return }
      video = DownloadedFile(file: file)
    }
  }

  /// Downloads the file, then shows it in Quick Look when it can, or offers to share it otherwise.
  private func download() {
    downloadTask = Task {
      isDownloading = true
      defer {
        isDownloading = false
        downloadTask = nil
      }
      guard let file = await viewModel.file(of: message), !Task.isCancelled else { return }
      if QLPreviewController.canPreview(file.url as NSURL) {
        previewFile = file
      } else {
        downloaded = DownloadedFile(file: file)
      }
    }
  }

  private func cancelDownload() {
    downloadTask?.cancel()
    isDownloading = false
  }

  private var playedVideo: Binding<DownloadedFile?> {
    Binding(
      get: { video },
      set: { newValue in
        if newValue == nil, let current = video { viewModel.releaseDownloaded(current.file) }
        video = newValue
      })
  }

  private var sharedDownload: Binding<DownloadedFile?> {
    Binding(
      get: { downloaded },
      set: { newValue in
        if newValue == nil, let current = downloaded { viewModel.releaseDownloaded(current.file) }
        downloaded = newValue
      })
  }
}

/// How much of a sending picture, video or file is uploaded: a ring that fills smoothly over a dimmed disc, or a
/// spinning arc before the first progress arrives.
struct UploadProgressRing: View {
  let progress: Double?
  var diameter: CGFloat = 48
  var lineWidth: CGFloat = 4

  @State private var spins = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      Circle().fill(.black.opacity(0.35))
      Circle().stroke(.white.opacity(0.3), lineWidth: lineWidth).padding(lineWidth)
      Circle()
        .trim(from: 0, to: progress.map { max(0.03, $0) } ?? 0.25)
        .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        .rotationEffect(.degrees(progress == nil && spins ? 270 : -90))
        .padding(lineWidth)
        .animation(.easeOut(duration: 0.25), value: progress)
        .animation(
          progress == nil ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
          value: spins)
    }
    .frame(width: diameter, height: diameter)
    .onAppear { spins = !reduceMotion }
    .transition(.scale.combined(with: .opacity))
    .accessibilityElement()
    .accessibilityLabel(localized("Uploading"))
    .accessibilityValue(progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
  }
}

/// A downloaded file, as the sheet that offers it needs it.
struct DownloadedFile: Identifiable {
  let file: DownloadedMedia
  var url: URL { file.url }
  var id: URL { url }
}

/// Files downloaded for the share sheet: one, or every picture of an album.
struct DownloadedFiles: Identifiable {
  let files: [DownloadedMedia]
  var urls: [URL] { files.map(\.url) }
  let id = UUID()
}

/// A sheet that offers to open or share downloaded files.
struct ShareSheetLink: View {
  let urls: [URL]

  init(url: URL) { urls = [url] }
  init(urls: [URL]) { self.urls = urls }

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: urls.count > 1 ? "doc.on.doc.fill" : "doc.fill")
        .font(.system(size: 44)).foregroundStyle(SysColors.primary)
      Text(urls.count == 1 ? urls[0].lastPathComponent : localized("\(urls.count) files"))
        .textStyle(TextStyles.titleMedium).multilineTextAlignment(.center)
      ShareLink(items: urls) {
        Label(localized("Share"), systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
      }
      .buttonStyle(.twakePrimary)
    }
    .padding(24)
    .presentationDetents([.medium])
  }
}

/// A thumbnail loaded from the media repository; a neutral box with an icon while it loads or when it fails.
struct RemoteImage: View {
  let media: MediaReference
  let size: CGSize
  let repository: any MediaRepository
  /// Loads the whole file first (kept on the device for a picture just sent), scaled down to `size`, and falls back
  /// to the thumbnail.
  var prefersOriginal = false
  var images = DecodedImageCache.shared
  var retry: Binding<PictureRetry>?
  var onLoaded: () -> Void = {}

  @State private var image: Loaded?
  @State private var failed: Request?
  @State private var placeholder: Loaded?
  @Environment(\.displayScale) private var scale

  private struct Loaded {
    let source: String
    let image: UIImage
  }

  private struct Request: Hashable {
    let source: String
    let pixels: Int
    let attempt: Int
  }

  var body: some View {
    let request = Request(
      source: media.source, pixels: ImageDecoding.maxPixelSize(fitting: size, scale: scale),
      attempt: retry?.wrappedValue.attempt ?? 0)
    ZStack {
      if let shown = images.image(source: request.source, pixels: request.pixels)
        ?? stored(image, for: request)
      {
        Image(uiImage: shown).resizable().scaledToFill()
          .transition(.opacity)
      } else {
        if let placeholder = stored(placeholder, for: request) {
          // The sender's blurred colours hold the place while the picture loads.
          Image(uiImage: placeholder).resizable().scaledToFill()
        } else {
          Rectangle().fill(SysColors.surface)
        }
        if failed == request {
          if retry == nil {
            Image(systemName: "photo").foregroundStyle(SysColors.textSecondary)
          } else {
            RetryPictureBadge()
          }
        } else {
          ProgressView()
        }
      }
    }
    .task(id: request) { await load(request) }
  }

  private func stored(_ loaded: Loaded?, for request: Request) -> UIImage? {
    loaded?.source == request.source ? loaded?.image : nil
  }

  private func load(_ request: Request) async {
    if let cached = images.image(source: request.source, pixels: request.pixels) {
      image = Loaded(source: request.source, image: cached)
      failed = nil
      retry?.wrappedValue.finished(isShown: true)
      onLoaded()
      return
    }
    retry?.wrappedValue.started()
    failed = nil
    let hash = media.blurhash
    if stored(image, for: request) == nil, let hash {
      let drawn = await Task.detached(priority: .userInitiated) {
        BlurHashImage.image(from: hash)
      }.value
      guard !Task.isCancelled else { return }
      if let drawn { placeholder = Loaded(source: request.source, image: drawn) }
    }
    let thumbnail = ThumbnailImage(
      media: media, width: Int(size.width * scale), height: Int(size.height * scale),
      maxPixelSize: request.pixels, prefersOriginal: prefersOriginal)
    let loaded = await images.load(source: request.source, pixels: request.pixels) {
      [repository] in await thumbnail.load(from: repository)
    }
    guard !Task.isCancelled else { return }
    if let loaded {
      withAnimation(.easeIn(duration: 0.25)) {
        image = Loaded(source: request.source, image: loaded)
      }
    }
    failed = loaded == nil ? request : nil
    if loaded != nil { onLoaded() }
    retry?.wrappedValue.finished(isShown: loaded != nil || stored(image, for: request) != nil)
  }
}

struct RetryPictureBadge: View {
  var body: some View {
    ViewThatFits {
      Label(localized("Tap to retry"), systemImage: "arrow.clockwise")
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
      Image(systemName: "arrow.clockwise")
        .padding(10)
        .background(.regularMaterial, in: Circle())
    }
    .textStyle(TextStyles.labelMedium)
    .foregroundStyle(SysColors.onSurface)
    .padding(4)
  }
}

/// Pictures full screen, as the Flutter image viewer: swipe between the pictures of an album, pinch or double-tap to
/// zoom, Close, Share and Save to Photos. They are toolbar buttons, so iOS places them: Close in the navigation bar,
/// Share and Save in the bottom bar on a phone, all in the side rail on the unfolded Duo, as Photos does.
struct ImageViewer: View {
  let pictures: [MediaReference]
  let repository: any MediaRepository
  let title: String
  let library: any PhotoLibrarySaving
  let pasteboard: any PasteboardWriting
  let mayCopy: @MainActor (MediaReference) -> Bool

  let startIndex: Int
  let preloadsNeighbours: Bool

  @Environment(\.dismiss) private var dismiss
  @State private var index: Int?
  @State private var pages: AlbumImageCache
  @State private var memoryGeneration = 0
  @State private var isSaving = false
  @State private var copier = PictureCopier()
  @State private var notice: ViewerNotice?

  init(
    pictures: [MediaReference], startIndex: Int, repository: any MediaRepository, title: String,
    library: any PhotoLibrarySaving = SystemPhotoLibrary(),
    pasteboard: any PasteboardWriting = SystemPasteboard(),
    preloadsNeighbours: Bool = true,
    mayCopy: @escaping @MainActor (MediaReference) -> Bool
  ) {
    self.mayCopy = mayCopy
    self.preloadsNeighbours = preloadsNeighbours
    self.pasteboard = pasteboard
    self.pictures = pictures
    self.repository = repository
    self.title = title
    self.library = library
    self.startIndex = startIndex
    // The scroll view reads its first page from here; set later, in `onAppear`, a long list of lazy pages could land
    // on another one.
    _index = State(initialValue: startIndex)
    _pages = State(initialValue: AlbumImageCache(focus: startIndex))
  }

  private var currentIndex: Int { index ?? startIndex }

  var body: some View {
    NavigationStack {
      // A paged scroll view, not a TabView: a paged TabView ignores the page it is first given.
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(pictures.indices, id: \.self) { position in
            ZoomablePicture(
              media: pictures[position], repository: repository,
              load: AlbumPages.loads(
                position, current: currentIndex, count: pictures.count,
                preloads: preloadsNeighbours, isLoaded: pages.images[position] != nil),
              memoryGeneration: memoryGeneration
            ) { loaded in
              pages.remember(loaded, at: position, count: pictures.count)
            }
            .containerRelativeFrame([.horizontal, .vertical])
            .id(position)
          }
        }
        .scrollTargetLayout()
      }
      .scrollTargetBehavior(.paging)
      .scrollIndicators(.hidden)
      .scrollPosition(id: $index)
      .onChange(of: currentIndex) { _, idx in
        pages.focus(idx, count: pictures.count)
      }
      .onReceive(
        NotificationCenter.default.publisher(
          for: UIApplication.didReceiveMemoryWarningNotification)
      ) { _ in
        pages.release()
        memoryGeneration += 1
      }
      .clipped()
      .background(Color.black.ignoresSafeArea())
      .navigationTitle(pictures.count > 1 ? "\(currentIndex + 1) / \(pictures.count)" : title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(.black, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbarBackground(.black, for: .bottomBar)
      .toolbarColorScheme(.dark, for: .bottomBar)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(localized("Close"), systemImage: "xmark") { dismiss() }
        }
        if let image = pages.images[currentIndex] {
          ToolbarItem(placement: .bottomBar) {
            ShareLink(
              item: Image(uiImage: image),
              preview: SharePreview(title, image: Image(uiImage: image))
            ) {
              Image(systemName: "square.and.arrow.up")
            }
            .accessibilityLabel(localized("Share"))
          }
          if mayCopy(pictures[currentIndex]) {
            ToolbarItem(placement: .bottomBar) {
              if copier.isCopying {
                ProgressView().tint(.white).accessibilityLabel(localized("Loading"))
              } else {
                Button(localized("Copy Picture"), systemImage: "doc.on.doc") {
                  copy(pictures[currentIndex])
                }
                .disabled(isSaving)
              }
            }
          }
          ToolbarItem(placement: .bottomBar) {
            Button(localized("Save to Photos"), systemImage: "square.and.arrow.down") {
              Task { await save(pictures[currentIndex]) }
            }
            .disabled(isSaving)
          }
        }
      }
    }
    .overlay(alignment: .top) {
      if let notice {
        Toast(
          text: notice.text,
          systemImage: notice.isSuccess ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        )
      }
    }
    .animation(.spring(response: 0.4, dampingFraction: 0.8), value: notice)
    .sensoryFeedback(trigger: notice) { _, new in
      guard let new else { return nil }
      return new.isSuccess ? .success : .error
    }
    .onDisappear { copier.cancel() }
    .task(id: notice) {
      guard let notice else { return }
      AccessibilityNotification.Announcement(notice.text).post()
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { self.notice = nil }
    }
  }

  private func save(_ picture: MediaReference) async {
    guard !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    let outcome = await SaveToPhotosOutcome.saving(picture: picture, from: repository, to: library)
    notice = ViewerNotice(text: outcome.text, isSuccess: outcome.isSaved)
  }

  private func copy(_ picture: MediaReference) {
    copier.start(
      picture, from: repository, to: pasteboard, stillAllowed: { mayCopy(picture) },
      finished: { outcome in
        guard let outcome else { return }
        notice = ViewerNotice(text: outcome.text, isSuccess: outcome == .copied)
      })
  }
}

struct ViewerNotice: Equatable {
  let text: String
  let isSuccess: Bool
}

/// One picture of the viewer: it loads, fades in, and zooms with a pinch or a double tap.
enum AlbumPages {
  static func nearby(index: Int, count: Int) -> Set<Int> {
    Set((index - 1)...(index + 1)).filter { $0 >= 0 && $0 < count }
  }

  static func loads(
    _ position: Int, current: Int, count: Int, preloads: Bool, isLoaded: Bool
  ) -> Bool {
    guard nearby(index: current, count: count).contains(position) else { return false }
    return preloads || isLoaded || position == current
  }
}

struct AlbumImageCache {
  private(set) var focus: Int
  private(set) var images: [Int: UIImage] = [:]

  var count: Int { images.count }

  init(focus: Int = 0) { self.focus = focus }

  mutating func remember(_ image: UIImage, at index: Int, count: Int) {
    let keep = AlbumPages.nearby(index: focus, count: count)
    guard keep.contains(index) else { return }
    images[index] = image
  }

  mutating func focus(_ index: Int, count: Int) {
    focus = index
    let keep = AlbumPages.nearby(index: index, count: count)
    images = images.filter { keep.contains($0.key) }
  }

  mutating func release() { images.removeAll() }
}

struct ZoomablePicture: View {
  let media: MediaReference
  let repository: any MediaRepository
  let load: Bool
  let memoryGeneration: Int
  @State var retries = PictureRetryHolder()
  let onLoad: (UIImage) -> Void

  @State private var image: UIImage?
  @State private var zoom: CGFloat = 1
  @State private var lastZoom: CGFloat = 1

  private var showsFullSize: Bool { zoom > 1 }

  private var taskID: String {
    "\(media.source)-\(load)-\(showsFullSize)-\(memoryGeneration)-\(retries.retry.attempt)"
  }

  var body: some View {
    ZStack {
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFit()
          .scaleEffect(zoom)
          .gesture(
            MagnifyGesture()
              .onChanged { zoom = max(1, lastZoom * $0.magnification) }
              .onEnded { _ in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { zoom = min(zoom, 4) }
                lastZoom = zoom
              }
          )
          .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
              zoom = zoom > 1 ? 1 : 2.5
            }
            lastZoom = zoom
          }
          .transition(.opacity.combined(with: .scale(scale: 0.96)))
      } else if retries.retry.hasFailed {
        Button {
          _ = retries.retry.tap()
        } label: {
          VStack(spacing: 12) {
            Label(localized("Could not load the picture."), systemImage: "photo")
            Label(localized("Tap to retry"), systemImage: "arrow.clockwise")
          }
          .multilineTextAlignment(.center)
          .foregroundStyle(.white)
          .padding(24)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("Picture failed to load"))
        .accessibilityHint(localized("Double-tap to retry"))
      } else {
        ProgressView().tint(.white)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: memoryGeneration) { _, _ in
      image = nil
      zoom = 1
      lastZoom = 1
    }
    .task(id: taskID) {
      guard load else {
        image = nil
        return
      }
      retries.retry.started()
      do {
        let data = try await repository.content(media)
        let fullSize = showsFullSize
        let loaded = await Task.detached(priority: .userInitiated) {
          let limit =
            fullSize
            ? (ImageDecoding.longestSide(of: data) ?? ImageDecoding.viewerNeighborMaxPixelSize)
            : ImageDecoding.viewerNeighborMaxPixelSize
          return ImageDecoding.thumbnail(data: data, maxPixelSize: limit)
        }.value
        withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        retries.retry.finished(isShown: loaded != nil)
        if let loaded { onLoad(loaded) }
      } catch {
        if !Task.isCancelled { retries.retry.finished(isShown: image != nil) }
      }
    }
  }
}

/// Pictures sent together, as one album (Flutter `images_builder`, Telegram albums): two side by side, three as one
/// wide and two below, four or more in a two-column grid, at most six cells with "+N" on the last. A tap opens the
/// viewer on that picture.
struct AlbumGrid: View {
  let album: AlbumRowModel
  let width: CGFloat
  let viewModel: RoomViewModel

  @State private var viewerStart: ViewerStart?

  private static let spacing: CGFloat = 2
  private static let maxCells = 6

  private var pictures: [MediaReference] { album.messages.compactMap(\.media) }

  private var isBlurred: Bool {
    album.messages.contains { !viewModel.mediaAccess(to: $0).isPermitted }
  }

  private var isHeld: Bool {
    !isBlurred
      && album.messages.prefix(Self.maxCells).contains {
        viewModel.mediaAccess(to: $0) == .needsDownload
      }
  }

  private var heldSize: String? {
    let held = album.messages.filter { viewModel.mediaAccess(to: $0) == .needsDownload }
    let sizes = held.compactMap(\.media?.size)
    return sizes.count == held.count ? RoomViewModel.sizeText(sizes.reduce(0, +)) : nil
  }

  private var isPending: Bool {
    album.messages.contains { viewModel.mediaAccess(to: $0) == .pending }
  }

  var body: some View {
    ZStack { accessible }
      .onChange(of: isBlurred) { _, blurred in
        if blurred { viewerStart = nil }
      }
  }

  @ViewBuilder private var accessible: some View {
    if isPending {
      grid
    } else if isBlurred {
      Button {
        guard viewModel.focus == nil else { return }
        viewModel.mediaGate.reveal(album.messages)
      } label: {
        grid
          .allowsHitTesting(false)
          .overlay { ShowMediaBadge() }
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(localized("\(pictures.count) hidden pictures"))
      .accessibilityHint(localized("Double-tap to show"))
    } else if isHeld {
      Button {
        guard viewModel.focus == nil else { return }
        viewModel.mediaGate.download(album.messages)
      } label: {
        grid
          .allowsHitTesting(false)
          .overlay { DownloadMediaBadge(size: heldSize) }
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        [localized("\(pictures.count) pictures not downloaded"), heldSize].compactMap { $0 }
          .joined(separator: ", ")
      )
      .accessibilityHint(localized("Double-tap to download"))
    } else {
      grid
        .fullScreenCover(item: $viewerStart) { start in
          ImageViewer(
            pictures: pictures, startIndex: start.index, repository: viewModel.media,
            title: album.messages.first?.senderName ?? "",
            preloadsNeighbours: viewModel.mediaGate.network.downloadsMedia,
            mayCopy: { picture in
              album.messages.contains { $0.media == picture && viewModel.mayCopyPicture($0) }
            })
        }
    }
  }

  @ViewBuilder private var grid: some View {
    let cells = Array(pictures.prefix(Self.maxCells).enumerated())
    let half = (width - Self.spacing) / 2
    VStack(spacing: Self.spacing) {
      if cells.count == 3 {
        cell(cells[0], width: width, height: half)
        HStack(spacing: Self.spacing) {
          cell(cells[1], width: half, height: half)
          cell(cells[2], width: half, height: half)
        }
      } else {
        ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { row in
          HStack(spacing: Self.spacing) {
            cell(cells[row], width: row + 1 < cells.count ? half : width, height: half)
            if row + 1 < cells.count { cell(cells[row + 1], width: half, height: half) }
          }
        }
      }
    }
    .clipShape(.rect(cornerRadius: 12))
  }

  private func cell(
    _ entry: (offset: Int, element: MediaReference), width: CGFloat, height: CGFloat
  ) -> some View {
    Group {
      if isPending {
        PendingMediaView()
          .frame(width: width, height: height)
      } else if isBlurred || isHeld {
        HiddenMediaView(media: entry.element, label: "", showsButton: false)
          .frame(width: width, height: height)
          .clipped()
      } else {
        AlbumCell(
          width: width, height: height, media: entry.element, viewModel: viewModel,
          more: moreText(at: entry.offset)
        ) {
          viewModel.readerEngaged()
          viewerStart = ViewerStart(index: entry.offset)
        } overlay: { hasFailed in
          moreBadge(at: entry.offset, inCorner: hasFailed)
        }
      }
    }
  }

  private func moreText(at offset: Int) -> String {
    let hidden = pictures.count - Self.maxCells
    return offset == Self.maxCells - 1 && hidden > 0 ? "+\(hidden)" : ""
  }

  @ViewBuilder private func moreBadge(at offset: Int, inCorner: Bool) -> some View {
    let more = moreText(at: offset)
    if !more.isEmpty {
      if inCorner {
        Text(verbatim: more)
          .textStyle(TextStyles.labelMedium)
          .foregroundStyle(.white)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(.black.opacity(0.6), in: Capsule())
          .padding(4)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
      } else {
        ZStack {
          Color.black.opacity(0.45)
          Text(verbatim: more).textStyle(TextStyles.headlineSmall).foregroundStyle(.white)
        }
      }
    }
  }
}

private struct AlbumCell<Overlay: View>: View {
  let width: CGFloat
  let height: CGFloat
  let media: MediaReference
  let viewModel: RoomViewModel
  let more: String
  let open: () -> Void
  @ViewBuilder let overlay: (Bool) -> Overlay

  @State private var retry = PictureRetry()

  var body: some View {
    Button {
      guard viewModel.focus == nil else { return }
      if retry.tap() == .open { open() }
    } label: {
      RemoteImage(
        media: media, size: CGSize(width: width, height: height), repository: viewModel.media,
        retry: $retry, onLoaded: { viewModel.mediaGate.keep(media.source) }
      )
      .frame(width: width, height: height)
      .clipped()
      .overlay { overlay(retry.hasFailed) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(localized("Picture failed to load"), isEnabled: retry.hasFailed)
    .accessibilityHint(retry.hasFailed ? localized("Double-tap to retry") : "")
    .accessibilityValue(retry.hasFailed ? more : "")
  }
}

/// Which picture of an album the viewer opens on.
struct ViewerStart: Identifiable {
  let index: Int
  var id: Int { index }
}

enum HiddenGifReason: Equatable {
  case off
  case checking
  case unchecked
}

struct HiddenGifNotice: View {
  let reason: HiddenGifReason
  let retry: () -> Void

  var body: some View {
    switch reason {
    case .off:
      label(localized("GIF hidden"))
        .accessibilityElement(children: .combine)
        .accessibilityHint(localized("The owner of this chat turned GIFs off."))
    case .checking:
      ProgressView()
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(SysColors.surface, in: .rect(cornerRadius: 12))
        .accessibilityLabel(localized("Loading"))
    case .unchecked:
      Button(action: retry) {
        label(localized("GIF hidden: could not check this chat's settings. Tap to try again."))
      }
      .buttonStyle(.plain)
    }
  }

  private func label(_ text: String) -> some View {
    Label(text, systemImage: "eye.slash")
      .textStyle(TextStyles.bodyMedium)
      .foregroundStyle(SurfaceColors.secondaryText)
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .background(SysColors.surface, in: .rect(cornerRadius: 12))
  }
}
