import DesignSystem
import Domain
import Network
import Observation
import SwiftUI

/// The offline or connecting banner. The path comes from `NWPathMonitor` unless a test supplies one, merged with the
/// sync state. It starts online and hidden, and a gap shorter than `ConnectionBanner.revealDelay` stays hidden.
@MainActor @Observable
final class Connectivity {
  private(set) var banner: ConnectionBanner = .hidden
  private(set) var revisions = 0
  private var pathOffline = false
  private var sync: SyncState?
  private var unhealthySince: ContinuousClock.Instant?
  private var reveal: Task<Void, Never>?
  private let syncStates: @Sendable () -> AsyncStream<SyncState>
  private let paths: AsyncStream<Bool>?
  private let clock: @MainActor () -> ContinuousClock.Instant
  private let sleep: @Sendable (Duration) async throws -> Void
  @ObservationIgnored private let monitor: NWPathMonitor?

  init(
    syncStates: @escaping @Sendable () -> AsyncStream<SyncState> = { AsyncStream { $0.finish() } },
    paths: AsyncStream<Bool>? = nil,
    clock: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.syncStates = syncStates
    self.paths = paths
    self.clock = clock
    self.sleep = sleep
    if paths == nil {
      let monitor = NWPathMonitor()
      self.monitor = monitor
      monitor.pathUpdateHandler = { [weak self] path in
        let offline = path.status != .satisfied
        Task { @MainActor in self?.setPathOffline(offline) }
      }
      monitor.start(queue: DispatchQueue(label: "org.linagora.twake.connectivity"))
    } else {
      monitor = nil
    }
  }

  isolated deinit {
    monitor?.cancel()
    reveal?.cancel()
  }

  func watch() async {
    let syncTask = Task { @MainActor [weak self] in
      guard let self else { return }
      for await state in self.syncStates() { self.setSync(state) }
    }
    let pathTask = Task { @MainActor [weak self] in
      guard let self, let paths = self.paths else { return }
      for await offline in paths { self.setPathOffline(offline) }
    }
    await withTaskCancellationHandler {
      async let syncing: Void = syncTask.value
      async let pathing: Void = pathTask.value
      _ = await (syncing, pathing)
    } onCancel: {
      syncTask.cancel()
      pathTask.cancel()
    }
  }

  func setPathOffline(_ offline: Bool) {
    guard pathOffline != offline else { return }
    pathOffline = offline
    revisions += 1
    refresh()
  }

  func setSync(_ state: SyncState) {
    guard sync != state else { return }
    sync = state
    revisions += 1
    refresh()
  }

  private func refresh() {
    let raw = ConnectionBanner.immediate(pathOffline: pathOffline, sync: sync)
    let now = clock()
    if raw == .hidden {
      reveal?.cancel()
      reveal = nil
      unhealthySince = nil
      publish(.hidden)
      return
    }
    if unhealthySince == nil { unhealthySince = now }
    let since = unhealthySince ?? now
    if now >= since + ConnectionBanner.revealDelay {
      publish(raw)
      return
    }
    publish(.hidden)
    guard reveal == nil else { return }
    let wait = since + ConnectionBanner.revealDelay - now
    reveal = Task { [weak self] in
      try? await self?.sleep(wait)
      guard let self, !Task.isCancelled else { return }
      self.reveal = nil
      self.refresh()
    }
  }

  private func publish(_ banner: ConnectionBanner) {
    guard self.banner != banner else { return }
    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { self.banner = banner }
  }
}

/// The bar under the title while do not disturb is on, with the button that turns it off.
struct DoNotDisturbBanner: View {
  let onTurnOff: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "moon.fill").foregroundStyle(.indigo)
        .symbolEffect(.bounce, options: .nonRepeating)
      Text(localized("Do Not Disturb is on. You get no notifications."))
        .textStyle(TextStyles.labelMedium)
      Spacer(minLength: 4)
      Button(localized("Turn Off"), action: onTurnOff)
        .font(.footnote.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }
    .foregroundStyle(SysColors.onSurface)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .background(SysColors.surfaceVariant)
    .transition(.move(edge: .top).combined(with: .opacity))
    .accessibilityElement(children: .combine)
  }
}

/// The bar under the title while sync is recovering and the path is still up.
struct ConnectingBanner: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.triangle.2.circlepath")
        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
      Text(localized("Connecting…"))
        .textStyle(TextStyles.labelMedium)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(SysColors.onSurface)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .background(SysColors.surfaceVariant)
    .transition(.move(edge: .top).combined(with: .opacity))
    .accessibilityElement(children: .combine)
  }
}

/// The bar under the title while the device is offline, as Messages and Telegram show it: messages wait to be sent
/// and the list may be out of date until the network comes back.
struct OfflineBanner: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "wifi.slash")
        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
      Text(localized("No connection. Messages will be sent when you are back online."))
        .textStyle(TextStyles.labelMedium)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(SysColors.onSurface)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .background(SysColors.surfaceVariant)
    .transition(.move(edge: .top).combined(with: .opacity))
    .accessibilityElement(children: .combine)
  }
}
