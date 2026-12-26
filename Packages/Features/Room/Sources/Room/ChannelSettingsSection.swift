import DesignSystem
import Domain
import SwiftUI
import UIKit

struct ChannelSettingsSection: View {
  let viewModel: RoomDetailsViewModel
  let channel: ChannelSettings

  var body: some View {
    Section {
      Toggle(isOn: gifsBinding) {
        Label(localized("GIFs"), systemImage: "photo.on.rectangle.angled")
      }
      .disabled(!channel.isOwner || viewModel.isChangingChannel)
    } header: {
      Text(localized("Channel"))
    } footer: {
      Text(footer)
    }
    if let page = channel.publicPage, page.isShown {
      publicPageSection(page)
    }
  }

  private func publicPageSection(_ page: PublicPage) -> some View {
    Section {
      if page.showsSwitch {
        Toggle(isOn: publicPageBinding(page)) {
          Label(localized("Public web page"), systemImage: "globe")
        }
        .disabled(viewModel.isChangingChannel)
        .alert(
          localized("Turn on the public web page?"),
          isPresented: Bindable(viewModel).isConfirmingPublicPage
        ) {
          Button(localized("Turn On")) { Task { await viewModel.setPublicPage(true) } }
          Button(localized("Cancel"), role: .cancel) {}
        } message: {
          Text(
            localized(
              "Anyone on the web will be able to read the messages of this channel and the names of their authors, and see the channel's name, description, picture and number of followers. Search engines can index them."
            ))
        }
      }
      if let link = page.sharedLink {
        Button {
          UIPasteboard.general.url = link
          AccessibilityNotification.Announcement(localized("Public link copied")).post()
        } label: {
          Label(localized("Copy Public Link"), systemImage: "link")
        }
        .disabled(viewModel.isChangingChannel)
      }
    } footer: {
      if let text = publicPageFooter(page) {
        Text(text)
      }
    }
  }

  private func publicPageFooter(_ page: PublicPage) -> String? {
    guard page.isEnabled == true else { return localized("This channel has no public web page.") }
    if page.isKnownNotPublic {
      return localized("The page is not shown while this channel is not public.")
    }
    guard page.link != nil else { return nil }
    return localized(
      "Anyone on the web can read the messages of this channel, and search engines can index them.")
  }

  private func publicPageBinding(_ page: PublicPage) -> Binding<Bool> {
    Binding(
      get: { page.isEnabled == true },
      set: { enabled in
        if enabled {
          viewModel.isConfirmingPublicPage = true
        } else {
          Task { await viewModel.setPublicPage(false) }
        }
      })
  }

  private var gifsBinding: Binding<Bool> {
    Binding(
      get: { channel.gifsEnabled },
      set: { enabled in Task { await viewModel.setGifs(enabled) } })
  }

  private var footer: String {
    let state =
      channel.gifsEnabled
      ? localized("Members can send GIFs here.")
      : localized("GIFs are off: the GIF picker is hidden in this chat.")
    return channel.isOwner
      ? state : state + " " + localized("Only the owner of the chat changes it.")
  }
}
