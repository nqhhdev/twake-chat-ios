import DesignSystem
import Domain
import SwiftUI

struct EmojiPicker: View {
  let recents: @MainActor () async -> [String]
  let pick: (String) -> Void

  @State private var query = ""
  @State private var recentKeys: [String] = []
  @AppStorage("emoji.skinTone") private var toneValue = 0
  @ScaledMetric(relativeTo: .title) private var cell: CGFloat = 44
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var library: EmojiLibrary { .shared }
  private var tone: Emoji.SkinTone { Emoji.SkinTone(rawValue: toneValue) ?? .standard }

  var body: some View {
    Group {
      if let catalog = library.catalog {
        grid(of: catalog)
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .searchable(
      text: $query, placement: .navigationBarDrawer(displayMode: .always),
      prompt: Text(localized("Search emojis"))
    )
    .autocorrectionDisabled()
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) { toneMenu }
    }
    .task { await library.load() }
    .task { recentKeys = await recents() }
  }

  private func grid(of catalog: EmojiCatalog) -> some View {
    let sections = catalog.search(query)
    let recent = query.isEmpty ? recentKeys.filter { catalog.emoji(for: $0) != nil } : []
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 4)], spacing: 4) {
          if !recent.isEmpty {
            Section {
              ForEach(recent, id: \.recentId) { key in
                button(key, name: catalog.emoji(for: key)?.name ?? key)
              }
            } header: {
              header(localized("Recently used"))
            }
          }
          ForEach(sections) { section in
            Section {
              ForEach(section.emojis) { emoji in
                button(emoji.character(in: tone), name: emoji.name)
              }
            } header: {
              header(section.category.title).id(section.category)
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
      }
      .scrollDismissesKeyboard(.immediately)
      .overlay {
        if sections.isEmpty { ContentUnavailableView.search(text: query) }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if query.isEmpty { categoryBar(sections, proxy: proxy) }
      }
    }
  }

  private func header(_ title: String) -> some View {
    Text(title)
      .font(.footnote.weight(.semibold))
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, 12)
      .accessibilityAddTraits(.isHeader)
  }

  static func spokenName(_ name: String, of key: String) -> String {
    let tone = Emoji.skinTone(of: key)
    return tone == .standard ? name : "\(name), \(tone.title)"
  }

  private func button(_ key: String, name: String) -> some View {
    Button {
      pick(key)
    } label: {
      Text(key).font(.system(size: cell * 0.68)).frame(width: cell, height: cell)
    }
    .buttonStyle(PressScaleButtonStyle())
    .accessibilityLabel(localized("React \(Self.spokenName(name, of: key))"))
  }

  private func categoryBar(
    _ sections: [EmojiCatalog.Section], proxy: ScrollViewProxy
  ) -> some View {
    HStack(spacing: 0) {
      ForEach(sections) { section in
        Button {
          withAnimation(reduceMotion ? nil : .snappy) {
            proxy.scrollTo(section.category, anchor: .top)
          }
        } label: {
          Image(systemName: section.category.symbol)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(section.category.title)
      }
    }
    .foregroundStyle(SysColors.textSecondary)
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
    .background(.bar)
  }

  private var toneMenu: some View {
    Menu {
      Picker(localized("Skin tone"), selection: $toneValue) {
        ForEach(Emoji.SkinTone.allCases, id: \.rawValue) { tone in
          Text(verbatim: "\(tone.sample)  \(tone.title)").tag(tone.rawValue)
        }
      }
    } label: {
      Text(verbatim: tone.sample)
    }
    .accessibilityLabel(localized("Skin tone"))
    .accessibilityValue(tone.title)
  }
}

extension String {
  fileprivate var recentId: String { "recent-" + self }
}

extension Emoji.SkinTone {
  var sample: String {
    let hand = "\u{270B}"
    guard self != .standard, let modifier = Unicode.Scalar(0x1F3FA + rawValue) else { return hand }
    return hand + String(modifier)
  }

  var title: String {
    switch self {
    case .standard: localized("No skin tone")
    case .light: localized("Light skin tone")
    case .mediumLight: localized("Medium-light skin tone")
    case .medium: localized("Medium skin tone")
    case .mediumDark: localized("Medium-dark skin tone")
    case .dark: localized("Dark skin tone")
    }
  }
}

extension Emoji.Category {
  var title: String {
    switch self {
    case .people: localized("Smileys & People")
    case .nature: localized("Animals & Nature")
    case .food: localized("Food & Drink")
    case .travel: localized("Travel & Places")
    case .activities: localized("Activities")
    case .objects: localized("Objects")
    case .symbols: localized("Symbols")
    case .flags: localized("Flags")
    }
  }

  var symbol: String {
    switch self {
    case .people: "face.smiling"
    case .nature: "leaf"
    case .food: "fork.knife"
    case .travel: "car"
    case .activities: "soccerball"
    case .objects: "lightbulb"
    case .symbols: "number"
    case .flags: "flag"
    }
  }
}
