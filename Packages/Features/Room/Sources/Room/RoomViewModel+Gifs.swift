import Domain
import Foundation
import Observation

extension RoomViewModel {
  func loadGifsAvailability() async {
    if !gifsRuleKnown, let remembered = await repository.rememberedGifRule(), !gifsRuleKnown {
      gifsRuleKnown = true
      gifsOff = !remembered
    }
    await applyGifRule(await repository.gifsEnabled())
  }

  func gifsChanged(enabled: Bool) async {
    await applyGifRule(enabled)
  }

  private func applyGifRule(_ enabled: Bool?) async {
    gifsRuleKnown = enabled != nil
    gifsRuleUnanswered = enabled == nil
    gifsOff = enabled != true
    guard enabled == true, let gifs else {
      gifsAvailable = false
      return
    }
    let isReachable = await gifs.searchPlaceholder() != nil
    gifsAvailable = isReachable && !gifsOff
  }

  func mediaAccess(to message: TimelineMessage) -> MessageMediaAccess {
    mediaGate.access(of: message, gifsOff: gifsOff)
  }

  var hiddenGifReason: HiddenGifReason {
    if gifsRuleKnown { return .off }
    return gifsRuleUnanswered ? .unchecked : .checking
  }

  func followGifRule() async {
    let changes = await repository.gifRuleChanges()
    await loadGifsAvailability()
    for await _ in changes { await loadGifsAvailability() }
  }

  nonisolated static func isHiddenGif(_ message: TimelineMessage, gifsOff: Bool) -> Bool {
    guard gifsOff else { return false }
    return isGif(message)
  }

  nonisolated static func isGif(_ message: TimelineMessage) -> Bool {
    switch message.body {
    case .image, .sticker: GifFormat.isGif(mimeType: message.media?.mimeType)
    case .file(let name, _): GifFormat.isGif(mimeType: message.media?.mimeType, fileName: name)
    default: false
    }
  }

  nonisolated static func isGif(mimeType: String?, fileURL: URL) -> Bool {
    if GifFormat.isGif(mimeType: mimeType, fileName: fileURL.lastPathComponent) { return true }
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
    defer { try? handle.close() }
    return GifFormat.isGif(header: (try? handle.read(upToCount: 6)) ?? Data())
  }

  static let gifsOffRefusal = localized(
    "GIFs are off in this chat, so GIF files cannot be sent here.")

  static let gifsUnknownRefusal = localized(
    "Could not check this chat's settings, so the GIF was not sent. Please try again.")

  func gifRefusal() async -> String? {
    if !gifsRuleKnown { await loadGifsAvailability() }
    guard gifsOff else { return nil }
    return gifsRuleKnown ? Self.gifsOffRefusal : Self.gifsUnknownRefusal
  }

  func refusesGif(mimeType: String?, fileURL: URL) async -> Bool {
    guard Self.isGif(mimeType: mimeType, fileURL: fileURL), let refusal = await gifRefusal() else {
      return false
    }
    errorMessage = refusal
    return true
  }

  func sendable(_ loaded: [AttachmentLoader.Loaded]) async -> [AttachmentLoader.Loaded] {
    let gifs = loaded.filter { Self.isGif(mimeType: $0.mimeType, fileURL: $0.fileURL) }
    guard !gifs.isEmpty, let refusal = await gifRefusal() else { return loaded }
    let refused = Set(gifs.map(\.id))
    gifs.forEach(AttachmentLoader.remove)
    errorMessage = refusal
    return loaded.filter { !refused.contains($0.id) }
  }

  func makeGifPicker() -> GifPicker? {
    guard gifsAvailable, let gifs else { return nil }
    return GifPicker(repository: gifs, locale: Self.gifLocale())
  }

  static func gifLocale(_ locale: Locale = .current) -> String {
    locale.language.languageCode?.identifier ?? "en"
  }

  public func send(gif: Gif) async {
    guard let gifs else { return }
    errorMessage = nil
    uploadCount += 1
    beginSend()
    let file: GifFile
    do {
      file = try await gifs.download(gif)
    } catch {
      endSend()
      uploadCount -= 1
      errorMessage =
        error == .expired
        ? localized("This GIF is no longer available. Search again.")
        : localized("Could not download the GIF. Please try again.")
      return
    }
    uploadCount -= 1
    let width = gif.width > 0 ? gif.width : nil
    let height = gif.height > 0 ? gif.height : nil
    endSend()
    await send(
      attachment: .image(width: width, height: height), fileURL: file.fileURL,
      mimeType: file.mimeType, size: file.size)
    try? FileManager.default.removeItem(at: file.fileURL.deletingLastPathComponent())
  }
}

@MainActor @Observable
final class GifPicker {
  enum Phase: Equatable {
    case loading
    case loaded
    case failed
  }

  private(set) var placeholder = ""
  private(set) var gifs: [Gif] = []
  private(set) var phase = Phase.loading
  private(set) var next: String?
  private(set) var isLoadingMore = false
  var query = "" {
    didSet {
      guard query != oldValue else { return }
      scheduleSearch()
    }
  }

  @ObservationIgnored private let repository: any GifRepository
  @ObservationIgnored private let locale: String
  @ObservationIgnored var searchDelay: Duration = .milliseconds(300)
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var shownSearch = ""

  init(repository: any GifRepository, locale: String) {
    self.repository = repository
    self.locale = locale
  }

  func start() async {
    placeholder = await repository.searchPlaceholder() ?? ""
    await load(search: query.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  var isEmpty: Bool { phase == .loaded && gifs.isEmpty }

  func loadMore() async {
    guard let cursor = next, !isLoadingMore else { return }
    isLoadingMore = true
    defer { isLoadingMore = false }
    let search = shownSearch
    guard let page = await fetch(search: search, cursor: cursor), search == shownSearch else {
      return
    }
    let known = Set(gifs.map(\.id))
    gifs += page.results.filter { !known.contains($0.id) }
    next = page.next
  }

  private func scheduleSearch() {
    searchTask?.cancel()
    let delay = searchDelay
    searchTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      await self.load(search: self.query.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  private func load(search: String) async {
    if gifs.isEmpty { phase = .loading }
    shownSearch = search
    let page = await fetch(search: search, cursor: nil)
    guard search == shownSearch else { return }
    guard let page else {
      phase = .failed
      return
    }
    gifs = page.results
    next = page.next
    phase = .loaded
  }

  private func fetch(search: String, cursor: String?) async -> GifPage? {
    search.isEmpty
      ? await repository.trending(cursor: cursor, locale: locale)
      : await repository.search(search, cursor: cursor, locale: locale)
  }
}
