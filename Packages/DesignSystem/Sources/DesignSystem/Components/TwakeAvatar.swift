import SwiftUI

/// A round avatar with the first letter of a name, as twake-on-matrix `Avatar` shows it before a picture loads. The
/// colour is picked from the name, so one person keeps one colour. The Flutter app draws a gradient from
/// linagora-design-flutter's `avatarColors`; those colours are not copied yet, so this uses the Twake reference tones.
public struct TwakeAvatar: View {
  private let name: String
  private let size: CGFloat
  private let pictureID: String?
  private let load: (@Sendable (Int) async -> Data?)?

  @Environment(\.displayScale) private var displayScale
  @State private var loaded: UIImage?
  @State private var loadedKey: String?

  /// - Parameters:
  ///   - pictureID: Names the picture, so the avatar reloads when it changes; `nil` shows the initial only.
  ///   - load: Loads the picture; until it arrives, and when it fails, the initial shows.
  public init(
    name: String, size: CGFloat = 48, pictureID: String? = nil,
    load: (@Sendable (Int) async -> Data?)? = nil
  ) {
    self.name = name
    self.size = size
    self.pictureID = pictureID
    self.load = load
  }

  public var body: some View {
    ZStack {
      Text(Self.initial(of: name))
        .font(.custom(TextStyleToken.Weight.semibold.face, size: size * 0.42))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(Self.color(for: name), in: Circle())
      if let shown {
        Image(uiImage: shown)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipShape(Circle())
      }
    }
    .accessibilityHidden(true)
    .task(id: taskKey) {
      let edge = pixels
      guard let pictureID, let load else {
        loaded = nil
        loadedKey = nil
        return
      }
      let key = "\(pictureID)|\(edge)"
      if let cached = AvatarImageCache.shared.image(source: pictureID, pixels: edge) {
        loaded = cached
        loadedKey = key
        return
      }
      guard let data = await load(edge) else { return }
      let image = await Task.detached { AvatarImageCache.decoded(data, pixels: edge) }.value
      guard !Task.isCancelled, let image else { return }
      AvatarImageCache.shared.store(image, source: pictureID, pixels: edge)
      loaded = image
      loadedKey = key
    }
  }

  private var pixels: Int { Self.pixels(points: size, scale: displayScale) }

  private var taskKey: String {
    "\(pictureID ?? "")|\(pixels)"
  }

  private var shown: UIImage? {
    guard let pictureID else { return nil }
    let key = "\(pictureID)|\(pixels)"
    if loadedKey == key { return loaded }
    return AvatarImageCache.shared.image(source: pictureID, pixels: pixels)
  }

  private static func pixels(points: CGFloat, scale: CGFloat) -> Int {
    AvatarImageCache.pixels(points: points, scale: scale)
  }

  /// The first letter or digit of the name, upper-cased; a Matrix id's sigil is skipped.
  static func initial(of name: String) -> String {
    let letter = name.first { $0.isLetter || $0.isNumber }
    return letter.map { String($0).uppercased() } ?? "#"
  }

  static let palette: [ColorToken] = [
    RefColors.primary[tone: 40], RefColors.secondary[tone: 40], RefColors.tertiary[tone: 40],
    RefColors.primary[tone: 60], RefColors.secondary[tone: 60], RefColors.tertiary[tone: 60],
  ].compactMap { $0 }

  /// A stable colour for the name: the same name always gets the same colour, across launches.
  static func color(for name: String) -> ColorToken {
    let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7FFF_FFFF }
    return palette[sum % palette.count]
  }
}

#Preview("Avatars") {
  HStack {
    TwakeAvatar(name: "Alice")
    TwakeAvatar(name: "@bob:example.org")
    TwakeAvatar(name: "Charlie", size: 32)
  }
  .padding()
}
