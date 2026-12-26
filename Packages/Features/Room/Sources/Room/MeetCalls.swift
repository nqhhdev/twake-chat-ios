import DesignSystem
import Domain
import SwiftUI
import UIKit

@MainActor @Observable
public final class MeetCallViewModel {
  public let roomId: String
  /// The account's Meet base URL; `nil` until loaded, or when the server has no Meet.
  public private(set) var baseURL: URL?
  public private(set) var isStarting = false
  /// Shown when a call could not be started.
  public var errorMessage: String?
  private(set) var pendingJoin: URL?
  @ObservationIgnored private var userId = ""

  @ObservationIgnored private let repository: any MeetCallRepository
  @ObservationIgnored private let system: (any CallSystemReporting)?
  @ObservationIgnored private let center: CallCenter?
  @ObservationIgnored private let title: @MainActor () -> String
  @ObservationIgnored private var isJoining = false

  public init(
    roomId: String, repository: any MeetCallRepository,
    system: (any CallSystemReporting)? = nil, center: CallCenter? = nil,
    title: @escaping @MainActor () -> String = { "" }
  ) {
    self.roomId = roomId
    self.repository = repository
    self.system = system
    self.center = center
    self.title = title
  }

  public func load() async {
    userId = await repository.accountUserId() ?? ""
    baseURL = await repository.meetBaseURL()
  }

  /// Starts a call in the room; returns its link to open, or `nil` when none was started.
  public func start() async -> URL? {
    guard let baseURL, !isStarting else { return nil }
    isStarting = true
    defer { isStarting = false }
    do {
      return try await repository.startCall(
        inRoom: roomId, base: baseURL, text: MeetLink.startedTitle)
    } catch MeetCallError.notJoined {
      // The user left the room meanwhile: there is no call to start.
      return nil
    } catch MeetCallError.notEncrypted {
      errorMessage = localized(
        "This chat is not encrypted yet, so nothing was sent. Turn on encryption in the chat info, or leave the chat."
      )
      return nil
    } catch {
      errorMessage = localized("Failed to start the call")
      return nil
    }
  }

  public func join(_ link: URL, openOutside: @MainActor (URL) -> Void) async {
    guard let center, let baseURL, MeetLink.slug(of: link, base: baseURL) != nil else {
      openOutside(link)
      return
    }
    if center.isInCall(roomId: roomId), center.call?.url == link {
      center.restore()
    } else if center.call != nil {
      pendingJoin = link
    } else {
      await present(link, base: baseURL, in: center)
    }
  }

  func confirmJoin(_ link: URL) async {
    pendingJoin = nil
    guard let center, let baseURL else { return }
    await present(link, base: baseURL, in: center)
  }

  func cancelJoin() {
    pendingJoin = nil
  }

  private func present(_ link: URL, base: URL, in center: CallCenter) async {
    guard !isJoining else { return }
    isJoining = true
    defer { isJoining = false }
    let call = ActiveCall(
      session: MeetCallSession(url: link, userId: userId), title: title(), meetBase: base)
    await center.start(call, roomId: roomId, system: system)
  }

  /// The link to join when a message is a call on the account's Meet server, `nil` otherwise.
  public func link(of call: TimelineMessage.Call?) -> URL? {
    guard case .link(let text)? = call, let baseURL else { return nil }
    return MeetLink.callLink(text, base: baseURL)
  }
}

/// The header button that starts a call and opens it.
struct MeetCallButton: View {
  let calls: MeetCallViewModel
  @Environment(\.openURL) private var openURL

  var body: some View {
    if calls.isStarting {
      ProgressView()
    } else {
      Button(localized("Start video call"), systemImage: "video") {
        Task {
          if let link = await calls.start() {
            await calls.join(link) { openURL($0) }
          }
        }
      }
    }
  }
}

/// A call posted in the room: its title, and buttons to copy its link and to join it.
struct CallLinkCard: View {
  let link: URL
  /// Drawn in the long-press layer: the buttons do nothing there.
  var isPreview = false
  @Environment(\.openURL) private var openURL
  @Environment(MeetCallViewModel.self) private var calls: MeetCallViewModel?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(MeetLink.startedTitle, systemImage: "video.fill")
        .textStyle(TextStyles.bodyMedium)
        .foregroundStyle(SysColors.onSurface)
      HStack(spacing: 8) {
        Button(localized("Copy link"), systemImage: "doc.on.doc") {
          UIPasteboard.general.url = link
        }
        .buttonStyle(.bordered)
        .tint(SurfaceColors.tintedButton)
        Button(localized("Join call"), systemImage: "video") {
          Task { await calls?.join(link) { openURL($0) } }
        }
        .buttonStyle(.borderedProminent)
      }
      .controlSize(.small)
      .disabled(isPreview)
    }
  }
}

struct MeetCallPresentation: ViewModifier {
  let calls: MeetCallViewModel?

  func body(content: Content) -> some View {
    content
      .alert(
        calls?.errorMessage ?? "",
        isPresented: Binding(
          get: { calls?.errorMessage != nil }, set: { if !$0 { calls?.errorMessage = nil } })
      ) {
        Button(localized("OK"), role: .cancel) {}
      }
      .confirmationDialog(
        localized("End the current call?"),
        isPresented: Binding(
          get: { calls?.pendingJoin != nil }, set: { if !$0 { calls?.cancelJoin() } }),
        titleVisibility: .visible, presenting: calls?.pendingJoin
      ) { link in
        Button(localized("End call"), role: .destructive) {
          Task { await calls?.confirmJoin(link) }
        }
        .accessibilityIdentifier(A11yIdentifiers.room.confirmEndCall)
        Button(localized("Cancel"), role: .cancel) {}
      } message: { _ in
        Text(localized("You are already in a call. End it to join this one?"))
      }
  }
}
