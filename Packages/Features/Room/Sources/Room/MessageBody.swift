import DesignSystem
import Domain
import MapKit
import SwiftUI

/// The content of a message, by kind. A text, emote or notice shows as its sender formatted it when it has an HTML
/// body (bold, links, mentions, quotes, lists, code), as the web client draws it.
struct MessageBody: View {
  let content: TimelineMessage.Body
  var formatted: AttributedString?
  /// This device is verified, which decides the help under a message that cannot be decrypted.
  var isDeviceVerified = true
  var emotes: RoomViewModel?
  var showsEmoteImages = true
  var cache = MessageTextCache.shared
  @State private var parsedInBackground: (source: String, text: AttributedString)?
  @State private var held = HeldText()

  @MainActor final class HeldText {
    var parsed: (source: String, text: AttributedString)?

    func text(for source: String, in cache: MessageTextCache) -> AttributedString? {
      if let parsed, parsed.source == source { return parsed.text }
      guard let cached = cache.cachedText(for: source) else { return nil }
      parsed = (source, cached)
      return cached
    }
  }
  /// The reader tapped the message: its spoilers show.
  @State private var revealsSpoilers = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// The text with each spoiler covered by a solid block and its links turned off, until revealed.
  static func concealingSpoilers(_ text: AttributedString) -> AttributedString {
    var result = text
    for run in text.runs where run[SpoilerAttribute.self] == true {
      result[run.range].foregroundColor = .clear
      result[run.range].backgroundColor = Color.secondary.opacity(0.45)
      result[run.range].link = nil
    }
    return result
  }

  nonisolated static func spoken(_ text: AttributedString) -> String {
    text.runs.map { run in
      run[SpoilerAttribute.self] == true
        ? localized("Spoiler") : String(text[run.range].characters)
    }.joined()
  }

  /// A formatted text, its spoilers covered until the reader taps it.
  @ViewBuilder private func rich(_ text: AttributedString) -> some View {
    if text.hasSpoiler {
      Text(revealsSpoilers ? text : Self.concealingSpoilers(text))
        .contentTransition(.opacity)
        .onTapGesture {
          withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) { revealsSpoilers.toggle() }
        }
        .accessibilityLabel(
          Text(revealsSpoilers ? String(text.characters) : Self.spoken(text))
        )
        .accessibilityHint(
          revealsSpoilers ? localized("Hides the spoiler") : localized("Shows the spoiler")
        )
        .accessibilityAddTraits(.isButton)
    } else if text.hasEmotes, let emotes {
      EmoteText(text: text, viewModel: emotes, showsImages: showsEmoteImages)
    } else {
      Text(text)
    }
  }

  static func plain(_ text: String) -> AttributedString {
    MessageTextCache.shared.text(for: text)
  }

  func shownText(of source: String) -> AttributedString? {
    if let formatted { return formatted }
    if source.utf16.count <= MessageTextCache.backgroundThreshold {
      return cache.text(for: source)
    }
    if let text = held.text(for: source, in: cache) { return text }
    return parsedInBackground?.source == source ? parsedInBackground?.text : nil
  }

  static func placeholder(of source: String) -> String {
    source.replacingOccurrences(
      of: #"\]\([^)\s]*\)"#, with: "]", options: .regularExpression)
  }

  @ViewBuilder private func written(
    _ source: String, as style: (AttributedString) -> AttributedString = { $0 }
  ) -> some View {
    if let text = shownText(of: source) {
      rich(style(text))
    } else {
      Text(verbatim: Self.placeholder(of: source))
        .redacted(reason: .placeholder)
        .task(id: source) {
          guard let text = await cache.loadText(for: source) else { return }
          held.parsed = (source, text)
          parsedInBackground = held.parsed
        }
    }
  }

  /// An emote, as "* text" in italics.
  static func emote(_ text: AttributedString) -> AttributedString {
    var line = AttributedString("* ") + text
    for run in line.runs {
      line[run.range].inlinePresentationIntent =
        (run.inlinePresentationIntent ?? []).union(.emphasized)
    }
    return line
  }

  /// The text "Select Text" opens, formatted as the bubble shows it but with its spoilers uncovered; `nil` for a
  /// message without text of its own to select (media, a deleted or an undecryptable message), or an empty one.
  static func selectableText(of content: TimelineMessage.Body, formatted: AttributedString?)
    -> AttributedString?
  {
    let text: AttributedString
    switch content {
    case .text(let plain), .notice(let plain): text = formatted ?? Self.plain(plain)
    case .emote(let plain): text = Self.emote(formatted ?? Self.plain(plain))
    default: return nil
    }
    return String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? nil : text
  }

  var body: some View {
    Group {
      switch content {
      case .text(let text): written(text)
      case .emote(let text): written(text, as: Self.emote)
      case .notice(let text): written(text).foregroundStyle(SurfaceColors.secondaryText)
      case .image(let caption): Label(caption ?? localized("Picture"), systemImage: "photo")
      case .video(let caption): Label(caption ?? localized("Video"), systemImage: "video")
      case .audio(let caption): Label(caption ?? localized("Audio"), systemImage: "waveform")
      case .file(let name, _): Label(name, systemImage: "doc")
      case .location(let text, let place):
        if let place {
          LocationCard(text: text, place: place)
        } else {
          Label(text, systemImage: "mappin.and.ellipse")
        }
      case .sticker(let text): Text(text)
      case .poll(let question): Label(question, systemImage: "chart.bar")
      case .redacted:
        Label(localized("This message has been deleted"), systemImage: "trash").foregroundStyle(
          SurfaceColors.secondaryText)
      case .unableToDecrypt(let reason):
        // The web's wording: the line, then why the key is missing or what brings it back.
        VStack(alignment: .leading, spacing: 2) {
          Label(
            localized("This message cannot be read on this device yet."),
            systemImage: "lock.badge.clock")
          Text(reason.help(isDeviceVerified: isDeviceVerified))
            .textStyle(TextStyles.labelSmall)
        }
        .foregroundStyle(SurfaceColors.secondaryText)
      case .unsupported:
        Text(localized("Unknown event")).foregroundStyle(SurfaceColors.secondaryText)
      }
    }
    .textStyle(TextStyleToken(size: 15, lineHeight: 20, weight: .regular, letterSpacing: 0))
    .foregroundStyle(SysColors.onSurface)
  }
}

/// A vertical stack as wide as its widest child at its natural size, but at most `maxWidth`; every child is then laid
/// out at that width, so text wraps at it and trailing parts (the time) line up on the right.
struct HuggingStack: Layout {
  let maxWidth: CGFloat
  var spacing: CGFloat = 4

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = width(of: subviews)
    let heights = subviews.map {
      $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }
    return CGSize(
      width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1)))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY
    for subview in subviews {
      let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
      subview.place(
        at: CGPoint(x: bounds.minX, y: y),
        proposal: ProposedViewSize(width: bounds.width, height: height))
      y += height + spacing
    }
  }

  private func width(of subviews: Subviews) -> CGFloat {
    min(maxWidth, subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0)
  }
}

/// Lays its children out in rows, as wide as `maxWidth` allows, starting a new row when the next child does not fit;
/// each row hugs the leading or the trailing edge. Reactions use it, so many of them wrap under the bubble instead of
/// making the chat wider than the screen.
struct WrappingStack: Layout {
  var spacing: CGFloat = 4
  var alignsTrailing = false

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let rows = Self.rows(
      of: sizes.map(\.width), maxWidth: proposal.width ?? .infinity, spacing: spacing)
    let width = rows.map { rowWidth($0, sizes) }.max() ?? 0
    let heights = rows.map { row in row.map { sizes[$0].height }.max() ?? 0 }
    return CGSize(
      width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    var y = bounds.minY
    for row in Self.rows(of: sizes.map(\.width), maxWidth: bounds.width, spacing: spacing) {
      var x = alignsTrailing ? bounds.maxX - rowWidth(row, sizes) : bounds.minX
      for index in row {
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sizes[index]))
        x += sizes[index].width + spacing
      }
      y += (row.map { sizes[$0].height }.max() ?? 0) + spacing
    }
  }

  private func rowWidth(_ row: [Int], _ sizes: [CGSize]) -> CGFloat {
    row.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(0, row.count - 1))
  }

  /// The children of each row, by index: as many as fit in `maxWidth`, and at least one, so a child wider than the
  /// row still shows.
  static func rows(of widths: [CGFloat], maxWidth: CGFloat, spacing: CGFloat) -> [[Int]] {
    var rows: [[Int]] = []
    var current: [Int] = []
    var used: CGFloat = 0
    for (index, width) in widths.enumerated() {
      let needed = current.isEmpty ? width : used + spacing + width
      if !current.isEmpty, needed > maxWidth {
        rows.append(current)
        current = [index]
        used = width
      } else {
        current.append(index)
        used = needed
      }
    }
    if !current.isEmpty { rows.append(current) }
    return rows
  }
}

struct LinkPreviewTask: ViewModifier {
  let url: URL?
  let viewModel: RoomViewModel

  private struct Request: Equatable {
    let url: URL?
    let downloads: Bool
  }

  func body(content: Content) -> some View {
    content.task(id: Request(url: url, downloads: viewModel.mediaGate.network.downloadsMedia)) {
      guard let url else { return }
      await viewModel.loadLinkPreview(of: url)
    }
  }
}

struct LinkPreviewSlot: View {
  let url: URL
  let width: CGFloat
  let viewModel: RoomViewModel
  let showsPicture: Bool

  var body: some View {
    if let preview = viewModel.shownPreview(of: url) {
      LinkPreviewCard(
        preview: preview, width: width, viewModel: viewModel, showsPicture: showsPicture
      )
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        viewModel.noteCardHeight($0, of: url, width: width)
      }
      .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    } else if let height = viewModel.reservedCardHeight(of: url, width: width) {
      Color.clear
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
  }
}

struct LinkPreviewCard: View {
  let preview: LinkPreview
  let width: CGFloat
  let viewModel: RoomViewModel
  var showsPicture = true
  @Environment(\.openURL) private var openURL

  var body: some View {
    Button {
      guard viewModel.focus == nil else { return }
      openURL(preview.url)
    } label: {
      card(preview)
    }
    .buttonStyle(.plain)
  }

  private func card(_ preview: LinkPreview) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if showsPicture, let image = preview.image {
        let height = min(160, width * (image.aspectRatio ?? 0.52))
        RemoteImage(
          media: image, size: CGSize(width: width, height: height), repository: viewModel.media
        )
        .frame(width: width, height: height)
        .clipped()
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(preview.siteName ?? preview.url.host() ?? "")
          .font(.caption.weight(.medium))
          .foregroundStyle(SurfaceColors.accent)
          .lineLimit(1)
        if let title = preview.title {
          Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
        }
        if let description = preview.description {
          Text(description).font(.footnote).foregroundStyle(SurfaceColors.secondaryText).lineLimit(
            3)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
    }
    .frame(width: width, alignment: .leading)
    .background(SysColors.surface.opacity(0.7))
    .clipShape(.rect(cornerRadius: 10))
    .overlay(alignment: .leading) {
      Rectangle().fill(SysColors.primary).frame(width: 3)
        .clipShape(.rect(topLeadingRadius: 10, bottomLeadingRadius: 10))
    }
    .accessibilityElement(children: .combine)
    .accessibilityHint(localized("Opens the link"))
  }
}

/// A location message: a still map with a pin, and the sender's text. A tap opens the place in Apple Maps.
private struct LocationCard: View {
  let text: String
  let place: GeoPoint
  @Environment(\.openURL) private var openURL

  private var coordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
  }

  var body: some View {
    Button {
      if let url = place.appleMapsURL { openURL(url) }
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        Map(
          initialPosition: .region(
            MKCoordinateRegion(center: coordinate, latitudinalMeters: 800, longitudinalMeters: 800)),
          interactionModes: []
        ) {
          Marker(String(), coordinate: coordinate)
        }
        .frame(height: 140)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .allowsHitTesting(false)
        Label(text, systemImage: "mappin.and.ellipse")
          .multilineTextAlignment(.leading)
        Text(localized("Open in Maps"))
          .textStyle(TextStyles.bodyMedium)
          .foregroundStyle(SurfaceColors.secondaryText)
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(localized("Location: \(text). Open in Maps"))
  }
}
