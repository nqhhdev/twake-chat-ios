import DesignSystem
import Domain
import SwiftUI

extension GifPicker: Identifiable {}

struct GifPickerSheet: View {
  @State var picker: GifPicker
  let onPick: (Gif) -> Void
  @Environment(\.dismiss) private var dismiss

  private let columns = [GridItem(.adaptive(minimum: 104), spacing: 4)]

  var body: some View {
    NavigationStack {
      ScrollView {
        content
          .padding(.horizontal, 8)
      }
      .navigationTitle(localized("GIFs"))
      .navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $picker.query, placement: .navigationBarDrawer(displayMode: .always),
        prompt: picker.placeholder.isEmpty ? localized("Search GIFs") : picker.placeholder
      )
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
      }
      .task { await picker.start() }
    }
    .presentationDetents([.medium, .large])
  }

  @ViewBuilder private var content: some View {
    switch picker.phase {
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity, minHeight: 200)
    case .failed:
      ContentUnavailableView(
        localized("GIFs are not available right now"), systemImage: "wifi.exclamationmark",
        description: Text(localized("Try again later.")))
    case .loaded where picker.gifs.isEmpty:
      ContentUnavailableView.search(text: picker.query)
    case .loaded:
      LazyVGrid(columns: columns, spacing: 4) {
        ForEach(picker.gifs) { gif in
          Button {
            dismiss()
            onPick(gif)
          } label: {
            AnimatedImage(url: gif.previewURL)
              .frame(height: 104)
              .frame(maxWidth: .infinity)
              .clipShape(.rect(cornerRadius: 8))
              .contentShape(.rect(cornerRadius: 8))
          }
          .buttonStyle(PressScaleButtonStyle())
          .accessibilityLabel(gif.title.isEmpty ? localized("GIF") : gif.title)
        }
      }
      if picker.next != nil {
        ProgressView()
          .frame(maxWidth: .infinity, minHeight: 44)
          .task(id: picker.gifs.count) { await picker.loadMore() }
      }
    }
  }
}
