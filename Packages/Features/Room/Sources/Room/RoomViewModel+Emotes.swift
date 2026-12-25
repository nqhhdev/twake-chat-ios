import Domain
import SwiftUI
import UIKit

extension RoomViewModel {
  static let emotePixels = 96

  func loadEmotes() async {
    emotes = await repository.emotes()
  }

  func emoteImage(_ source: String) -> UIImage? {
    emoteImages[source]
  }

  static func emoteCacheKey(_ source: String) -> String {
    "emote:\(emotePixels):" + source
  }

  func emotesAppeared(_ sources: [String]) {
    for source in sources { emotesOnScreen[source, default: 0] += 1 }
  }

  func emotesDisappeared(_ sources: [String]) {
    for source in sources {
      guard let count = emotesOnScreen[source] else { continue }
      emotesOnScreen[source] = count > 1 ? count - 1 : nil
    }
  }

  func dropEmoteImagesOffScreen() {
    emoteImages.removeAll(except: Set(emotesOnScreen.keys))
  }

  func loadEmoteImage(_ source: String) async {
    guard emoteImages[source] == nil, emoteLoads.insert(source).inserted else { return }
    defer { emoteLoads.remove(source) }
    let reference = MediaReference(source: source, mimeType: "image/*")
    let started = EncodedImageCache.shared.generation
    guard
      let data = try? await media.thumbnail(
        reference, width: Self.emotePixels, height: Self.emotePixels)
    else { return }
    EncodedImageCache.shared.store(
      data, for: Self.emoteCacheKey(source), loadedIn: started)
    let pixels = Self.emotePixels
    let still = await Task.detached {
      AnimatedImageDecoder.frame(from: data, maxPixelSize: pixels, index: 0).map {
        UIImage(cgImage: $0)
      }
    }.value
    emoteImages[source] = still
  }

  static func emoteSources(in text: AttributedString) -> [String] {
    var seen = Set<String>()
    return text.runs.compactMap { $0[EmoteAttribute.self] }.filter { seen.insert($0).inserted }
  }
}

private struct EmotesOnScreen: ViewModifier {
  let sources: [String]
  let viewModel: RoomViewModel

  func body(content: Content) -> some View {
    content
      .onAppear { viewModel.emotesAppeared(sources) }
      .onDisappear { viewModel.emotesDisappeared(sources) }
      .onChange(of: sources) { old, new in
        viewModel.emotesDisappeared(old)
        viewModel.emotesAppeared(new)
      }
  }
}

struct EmoteImage: View {
  let source: String
  let viewModel: RoomViewModel
  let side: CGFloat

  var body: some View {
    Group {
      if let image = viewModel.emoteImage(source) {
        if let data = EncodedImageCache.shared.data(for: RoomViewModel.emoteCacheKey(source)) {
          AnimatedImagePlayerRepresentable(data: data, contentMode: .scaleAspectFit)
        } else {
          Image(uiImage: image).resizable().scaledToFit()
        }
      } else {
        Color.clear
      }
    }
    .frame(width: side, height: side)
    .task(id: source) { await viewModel.loadEmoteImage(source) }
    .modifier(EmotesOnScreen(sources: [source], viewModel: viewModel))
  }
}

struct EmoteText: View {
  let text: AttributedString
  let viewModel: RoomViewModel
  var showsImages = true
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 22

  private var sources: [String] {
    showsImages ? RoomViewModel.emoteSources(in: text) : []
  }

  var body: some View {
    composed
      .task(id: sources) {
        for source in sources {
          await viewModel.loadEmoteImage(source)
        }
      }
      .modifier(EmotesOnScreen(sources: sources, viewModel: viewModel))
  }

  private var composed: Text {
    var result = Text(verbatim: "")
    for run in text.runs {
      let piece: Text
      if showsImages, let source = run[EmoteAttribute.self],
        let image = viewModel.emoteImage(source)
      {
        piece = Text(
          Image(uiImage: MessageTextCache.shared.emotes.image(image, of: source, side: side))
        )
        .accessibilityLabel(String(text[run.range].characters))
      } else {
        piece = Text(AttributedString(text[run.range]))
      }
      result = Text("\(result)\(piece)")
    }
    return result
  }

  static func resized(_ image: UIImage, side: CGFloat) -> UIImage {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return image }
    let scale = side / max(size.width, size.height)
    let target = CGSize(width: size.width * scale, height: size.height * scale)
    let still = image.images?.first ?? image
    return UIGraphicsImageRenderer(size: target).image { _ in
      still.draw(in: CGRect(origin: .zero, size: target))
    }
  }
}

@MainActor
final class EmoteResizeCache {
  private final class Entry {
    let original: UIImage
    let resized: UIImage
    init(original: UIImage, resized: UIImage) {
      self.original = original
      self.resized = resized
    }
  }

  private let resize: (UIImage, CGFloat) -> UIImage
  private let store = NSCache<NSString, Entry>()

  init(resize: @escaping (UIImage, CGFloat) -> UIImage = { EmoteText.resized($0, side: $1) }) {
    self.resize = resize
    store.countLimit = 200
  }

  func image(_ original: UIImage, of source: String, side: CGFloat) -> UIImage {
    let key = "\(side) \(source)" as NSString
    if let entry = store.object(forKey: key), entry.original === original { return entry.resized }
    let resized = resize(original, side)
    store.setObject(Entry(original: original, resized: resized), forKey: key)
    return resized
  }

  func removeAll() {
    store.removeAllObjects()
  }
}
