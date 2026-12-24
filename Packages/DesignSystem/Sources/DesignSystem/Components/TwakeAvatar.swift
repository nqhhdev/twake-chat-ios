import SwiftUI

/// A round avatar with the first letter of a name, as twake-on-matrix `Avatar` shows it before a picture loads. The
/// colour is picked from the name, so one person keeps one colour. The Flutter app draws a gradient from
/// linagora-design-flutter's `avatarColors`; those colours are not copied yet, so this uses the Twake reference tones.
public struct TwakeAvatar: View {
  private let name: String
  private let size: CGFloat
  private let pictureID: String?
  private let load: (@Sendable () async -> Data?)?

  var images = DecodedImageCache.shared

  @Environment(\.avatarAccount) private var account
  @Environment(\.displayScale) private var scale
  @State private var loaded: Loaded?

  struct Loaded {
    let request: Request
    let image: UIImage
  }

  struct Request: Hashable {
    let account: String?
    let source: String
    let pixels: Int
  }

  /// - Parameters:
  ///   - pictureID: Names the picture, so the avatar reloads when it changes; `nil` shows the initial only.
  ///   - load: Loads the picture; until it arrives, and when it fails, the initial shows.
  public init(
    name: String, size: CGFloat = 48, pictureID: String? = nil,
    load: (@Sendable () async -> Data?)? = nil
  ) {
    self.name = name
    self.size = size
    self.pictureID = pictureID
    self.load = load
  }

  public var body: some View {
    let request = pictureID.map {
      Request(
        account: account, source: $0, pixels: AvatarPicture.pixels(points: size, scale: scale))
    }
    ZStack {
      Text(Self.initial(of: name))
        .font(.custom(TextStyleToken.Weight.semibold.face, size: size * 0.42))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(Self.color(for: name), in: Circle())
      if let shown = shown(request) {
        Image(uiImage: shown)
          .resizable()
          .scaledToFill()
          .frame(width: size, height: size)
          .clipShape(Circle())
          .transition(.opacity)
      }
    }
    .accessibilityHidden(true)
    .task(id: request) { await show(request) }
  }

  private func shown(_ request: Request?) -> UIImage? {
    guard let request else { return nil }
    return cached(request) ?? Self.kept(loaded, for: request)
  }

  static func kept(_ loaded: Loaded?, for request: Request) -> UIImage? {
    loaded?.request == request ? loaded?.image : nil
  }

  private func cached(_ request: Request) -> UIImage? {
    guard let account = request.account else { return nil }
    return images.image(source: request.source, pixels: request.pixels, account: account)
  }

  private func show(_ request: Request?) async {
    guard let request, let load else {
      loaded = nil
      return
    }
    if let cached = cached(request) {
      loaded = Loaded(request: request, image: cached)
      return
    }
    let picture = AvatarPicture(pixels: request.pixels, load: load)
    let image: UIImage?
    if let account = request.account {
      image = await images.load(source: request.source, pixels: request.pixels, account: account) {
        await picture.image()
      }
    } else {
      image = await picture.image()
    }
    guard !Task.isCancelled, let image else { return }
    withAnimation(.easeIn(duration: 0.2)) { loaded = Loaded(request: request, image: image) }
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
