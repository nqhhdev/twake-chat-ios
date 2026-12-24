import DesignSystem
import Domain
import SwiftUI

struct HiddenMediaView: View {
  let media: MediaReference
  let label: String
  var showsButton = true
  @State private var blurred: UIImage?

  var body: some View {
    ZStack {
      Rectangle().fill(SysColors.surface)
      if let blurred {
        Image(uiImage: blurred).resizable().scaledToFill()
      }
      if showsButton { ShowMediaBadge() }
    }
    .task(id: media.blurhash) {
      guard let hash = media.blurhash else {
        blurred = nil
        return
      }
      blurred = await Task.detached(priority: .userInitiated) {
        BlurHashImage.image(from: hash)
      }.value
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
    .accessibilityHint(localized("Double-tap to show"))
  }

  static func label(of body: TimelineMessage.Body) -> String {
    switch body {
    case .video: localized("Hidden video")
    case .sticker: localized("Hidden sticker")
    default: localized("Hidden picture")
    }
  }
}

struct PendingMediaView: View {
  var body: some View {
    ZStack {
      Rectangle().fill(SysColors.surface)
      ProgressView()
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(localized("Loading"))
  }
}

struct ShowMediaBadge: View {
  var body: some View {
    ViewThatFits {
      Label(localized("Show"), systemImage: "eye")
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
      Image(systemName: "eye")
        .padding(10)
        .background(.regularMaterial, in: Circle())
    }
    .textStyle(TextStyles.labelMedium)
    .foregroundStyle(SysColors.onSurface)
    .padding(4)
  }
}
