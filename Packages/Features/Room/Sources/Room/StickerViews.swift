import DesignSystem
import Domain
import SwiftUI

struct StickerPickerSheet: View {
  let packs: [StickerPack]
  let repository: any MediaRepository
  let onPick: (Sticker) -> Void
  @Environment(\.dismiss) private var dismiss

  private let columns = [GridItem(.adaptive(minimum: 80), spacing: 8)]

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          ForEach(packs) { pack in
            Section {
              LazyVGrid(columns: columns, spacing: 8) {
                ForEach(pack.stickers) { sticker in
                  Button {
                    dismiss()
                    onPick(sticker)
                  } label: {
                    StickerImage(media: sticker.media, repository: repository)
                      .frame(width: 80, height: 80)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(PressScaleButtonStyle())
                  .accessibilityLabel(sticker.body)
                }
              }
            } header: {
              Text(pack.name)
                .textStyle(TextStyles.labelLarge)
                .foregroundStyle(SysColors.textSecondary)
            }
          }
        }
        .padding(16)
      }
      .navigationTitle(localized("Stickers"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

struct StickerImage: View {
  let media: MediaReference
  let repository: any MediaRepository
  var onLoaded: () -> Void = {}
  @State private var data: Data?

  var body: some View {
    ZStack {
      if data == nil { ProgressView() }
      AnimatedImagePlayerRepresentable(data: data, contentMode: .scaleAspectFit)
    }
    .task(id: media) {
      data = await StickerMedia.bytes(media, repository: repository)
      if data != nil { onLoaded() }
    }
  }
}

struct StickerMessage: View {
  let message: TimelineMessage
  let media: MediaReference
  let repository: any MediaRepository
  var access = MessageMediaAccess.shown
  var show: () -> Void = {}
  var shown: () -> Void = {}

  static let side: CGFloat = 160

  static func size(of media: MediaReference) -> CGSize {
    let ratio = media.aspectRatio ?? 1
    return ratio >= 1
      ? CGSize(width: side / ratio, height: side) : CGSize(width: side, height: side * ratio)
  }

  var body: some View {
    VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 2) {
      let size = Self.size(of: media)
      if access == .pending {
        PendingMediaView()
          .frame(width: size.width, height: size.height)
          .clipShape(.rect(cornerRadius: 12))
      } else if access == .blurred {
        Button(action: show) {
          HiddenMediaView(media: media, label: HiddenMediaView.label(of: message.body))
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
      } else if access == .needsDownload {
        Button(action: show) {
          HiddenMediaView(
            media: media, label: HiddenMediaView.downloadLabel(of: message.body),
            downloadSize: RoomViewModel.sizeText(media.size), isDownload: true
          )
          .frame(width: size.width, height: size.height)
          .clipShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
      } else {
        StickerImage(media: media, repository: repository, onLoaded: shown)
          .frame(width: size.width, height: size.height)
          .accessibilityElement()
          .accessibilityLabel(Text(localized("Sticker \(Self.text(of: message))")))
      }
      Text(message.date, format: .dateTime.hour().minute())
        .textStyle(TextStyles.labelSmall)
        .foregroundStyle(SysColors.textSecondary)
    }
  }

  static func text(of message: TimelineMessage) -> String {
    if case .sticker(let text) = message.body { text } else { "" }
  }
}
