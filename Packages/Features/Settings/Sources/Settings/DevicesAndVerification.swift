import DesignSystem
import Domain
import Foundation
import Observation
import SafariServices
import SwiftUI

/// Emoji verification of this session (Flutter `key_verification`): this device asks the user's other devices, or
/// another device asks this one; both show the same emojis, and the user confirms they match. The app keeps one per
/// sign-in so a request from another device shows wherever the user is.
@MainActor @Observable
public final class VerificationViewModel: Identifiable, PersonVerification {
  public private(set) var state: DeviceVerificationState = .unknown
  /// The step shown in the verification sheet; `nil` when none is under way.
  public private(set) var step: VerificationStep?
  public private(set) var errorMessage: String?
  /// A request from another device opened the sheet; it stays open through the steps until dismissed.
  public var isPresentingRequest = false
  public private(set) var peer: String?
  public private(set) var peerTrust: PersonTrust = .unknown
  public private(set) var personRequests: [PersonVerificationRequest] = []
  public private(set) var notice: String?
  public private(set) var offersRetry = false

  @ObservationIgnored var pause: @Sendable (Duration) async -> Void = {
    try? await Task.sleep(for: $0)
  }
  @ObservationIgnored private var flow = 0
  @ObservationIgnored private var sentFlow = 0
  @ObservationIgnored private var sending: Task<Void, Never>?
  @ObservationIgnored private let repository: any VerificationRepository

  public init(repository: any VerificationRepository) {
    self.repository = repository
  }

  private static let requestLifetime: Duration = .seconds(600)

  nonisolated public var id: ObjectIdentifier { ObjectIdentifier(self) }

  private var isFinished: Bool {
    [.verified, .cancelled, .failed].contains(step)
  }

  private var isBusy: Bool { step != nil && !isFinished }

  /// Follows verification steps until the calling task ends; the app runs it once signed in.
  public func follow() async {
    state = await repository.state()
    for await next in await repository.steps() {
      switch next {
      case .personRequest(let request):
        hold(request)
        if request.userId == peer, step == .waitingForOtherDevice { await crossed(request.userId) }
        continue
      case .incomingRequest:
        if isBusy, peer != nil { continue }
        flow += 1
        sentFlow = flow
        peer = nil
        notice = nil
        offersRetry = false
        isPresentingRequest = true
      default:
        if !isBusy || sentFlow != flow { continue }
      }
      withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { step = next }
      if next == .verified {
        state = await repository.state()
        if let peer {
          personRequests.removeAll { $0.userId == peer }
          await refreshPeerTrust()
        }
      }
    }
  }

  private func hold(_ request: PersonVerificationRequest) {
    personRequests.removeAll { $0.userId == request.userId }
    personRequests.append(request)
    Task { [weak self, pause] in
      await pause(Self.requestLifetime)
      self?.ignore(request)
    }
  }

  private func begin(with userId: String, at first: VerificationStep) {
    flow += 1
    peer = userId
    peerTrust = .unknown
    errorMessage = nil
    notice = nil
    offersRetry = false
    step = first
    isPresentingRequest = true
    let started = flow
    Task { [weak self, pause] in
      await pause(Self.requestLifetime)
      await self?.expire(started)
    }
  }

  private func expire(_ started: Int) async {
    guard flow == started, isBusy else { return }
    step = .failed
    await repository.cancel()
  }

  private func send(
    _ operation: @escaping @MainActor () async throws -> Void,
    failed: @escaping @MainActor (any Error) -> Void
  ) async {
    let mine = flow
    let previous = sending
    let task = Task {
      await previous?.value
      guard flow == mine else { return }
      do {
        try await operation()
        if flow == mine, isBusy { sentFlow = mine } else { await repository.cancel() }
      } catch {
        if flow == mine { failed(error) }
      }
    }
    sending = task
    await task.value
  }

  private func crossed(_ userId: String) async {
    personRequests.removeAll { $0.userId == userId }
    step = .cancelled
    offersRetry = true
    notice = localized(
      "You and \(userId) asked at the same time, so both requests stopped. Try again.")
    await repository.cancel()
  }

  public func trust(of userId: String) async -> PersonTrust {
    await repository.trust(of: userId)
  }

  public func refreshPeerTrust() async {
    guard let asked = peer else { return }
    let found = await repository.trust(of: asked)
    if peer == asked { peerTrust = found }
  }

  public func verify(userId: String) async {
    guard !isBusy else {
      isPresentingRequest = true
      return
    }
    if let pending = personRequests.first(where: { $0.userId == userId }) {
      await accept(pending)
      return
    }
    begin(with: userId, at: .waitingForOtherDevice)
    await send { [repository] in
      try await repository.requestVerification(of: userId)
    } failed: { [weak self] _ in
      self?.step = .failed
    }
  }

  public func accept(_ request: PersonVerificationRequest) async {
    guard personRequests.contains(request) else { return }
    guard !isBusy else {
      isPresentingRequest = true
      return
    }
    ignore(request)
    begin(with: request.userId, at: .starting)
    await send { [repository] in
      try await repository.acceptRequest(request)
    } failed: { [weak self] error in
      guard error as? VerificationError == .requestGone else {
        self?.step = .failed
        return
      }
      self?.step = .cancelled
      self?.notice = localized("\(request.userId) already cancelled that request.")
    }
  }

  public func refuse(_ request: PersonVerificationRequest) async {
    guard personRequests.contains(request) else { return }
    ignore(request)
    if !isBusy { try? await repository.refuseRequest(request) }
  }

  public func ignore(_ request: PersonVerificationRequest) {
    personRequests.removeAll { $0 == request }
  }

  public func refreshState() async {
    state = await repository.state()
  }

  /// Asks another of the user's devices to verify this one.
  public func start() async {
    errorMessage = nil
    notice = nil
    offersRetry = false
    flow += 1
    peer = nil
    step = .waitingForOtherDevice
    await send { [repository] in
      try await repository.requestVerification()
    } failed: { [weak self] _ in
      self?.step = nil
      self?.errorMessage = localized("Could not start the verification. Please try again.")
    }
  }

  public func accept() async {
    await answer { [repository] in try await repository.acceptRequest() }
  }

  public func confirm() async {
    await answer { [repository] in try await repository.confirm() }
  }

  public func decline() async {
    await answer { [repository] in try await repository.decline() }
  }

  private func answer(_ operation: @MainActor () async throws -> Void) async {
    let mine = flow
    do { try await operation() } catch { if flow == mine { step = .failed } }
  }

  /// Closes the sheet; a verification under way is cancelled.
  public func dismiss() async {
    let unfinished = step.map { ![.verified, .cancelled].contains($0) } ?? false
    flow += 1
    step = nil
    isPresentingRequest = false
    if unfinished { await repository.cancel() }
  }
}

/// The verification sheet: waiting, the request, the emojis to compare, then done.
public struct VerificationSheet: View {
  let viewModel: VerificationViewModel
  @Environment(\.dismiss) private var dismissSheet

  public init(viewModel: VerificationViewModel) {
    self.viewModel = viewModel
  }

  public var body: some View {
    NavigationStack {
      VStack(spacing: 20) {
        content
      }
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle(
        viewModel.peer == nil ? localized("Verify this device") : localized("Verify a person")
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(isFinished ? localized("Done") : localized("Cancel")) {
            Task {
              await viewModel.dismiss()
              dismissSheet()
            }
          }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .sensoryFeedback(.success, trigger: viewModel.step == .verified)
  }

  private var isFinished: Bool {
    [.verified, .cancelled, .failed].contains(viewModel.step)
  }

  private var waitingText: String {
    guard let peer = viewModel.peer else {
      return localized(
        "Open Twake Chat on another device signed in to your account, and accept the request there."
      )
    }
    return localized("Waiting for \(peer) to accept.")
  }

  private var emojiText: String {
    guard let peer = viewModel.peer else {
      return localized("Check that the same emojis show, in the same order, on the other device.")
    }
    return localized("Ask \(peer) to check that the same emojis show, in the same order.")
  }

  private var numberText: String {
    guard let peer = viewModel.peer else {
      return localized("Check that the same numbers show on the other device.")
    }
    return localized("Ask \(peer) to check that the same numbers show.")
  }

  private var verifiedText: String {
    guard let peer = viewModel.peer else { return localized("This device is verified.") }
    return viewModel.peerTrust == .verified
      ? localized("\(peer) is verified.") : localized("The verification with \(peer) finished.")
  }

  @ViewBuilder private var content: some View {
    switch viewModel.step {
    case .waitingForOtherDevice, .personRequest, nil:
      ProgressView()
      Text(waitingText)
        .multilineTextAlignment(.center)
        .foregroundStyle(SysColors.textSecondary)
    case .incomingRequest(let deviceName):
      Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(SysColors.primary)
      Text(localized("“\(deviceName)” wants to verify this device.")).font(.headline)
        .multilineTextAlignment(
          .center)
      HStack(spacing: 12) {
        Button(localized("Decline"), role: .cancel) { Task { await viewModel.dismiss() } }
          .buttonStyle(.bordered)
        Button(localized("Accept")) { Task { await viewModel.accept() } }
          .buttonStyle(.borderedProminent)
      }
    case .starting:
      ProgressView()
      Text(localized("Getting the emojis…")).foregroundStyle(SysColors.textSecondary)
    case .emojis(let emojis):
      Text(emojiText)
        .multilineTextAlignment(.center)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 12) {
        ForEach(Array(emojis.enumerated()), id: \.offset) { _, emoji in
          VStack(spacing: 4) {
            Text(emoji.symbol).font(.system(size: 40))
            Text(emoji.name).font(.caption).foregroundStyle(SysColors.textSecondary)
          }
          .accessibilityElement(children: .combine)
        }
      }
      matchButtons
    case .numbers(let numbers):
      Text(numberText)
        .multilineTextAlignment(.center)
      Text(numbers.map(String.init).joined(separator: "  "))
        .font(.system(size: 34, weight: .semibold, design: .monospaced))
      matchButtons
    case .verified:
      Image(systemName: "checkmark.seal.fill").font(.system(size: 56)).foregroundStyle(
        SysColors.success)
      Text(verifiedText).font(.headline).multilineTextAlignment(.center)
        .task {
          for _ in 0..<5 where viewModel.peerTrust != .verified {
            await viewModel.refreshPeerTrust()
            try? await Task.sleep(for: .seconds(1))
          }
        }
    case .cancelled:
      Image(systemName: "xmark.circle").font(.system(size: 48)).foregroundStyle(
        SysColors.textSecondary)
      Text(viewModel.notice ?? localized("The verification was cancelled."))
        .multilineTextAlignment(.center)
      if viewModel.offersRetry, let peer = viewModel.peer {
        Button(localized("Try again")) { Task { await viewModel.verify(userId: peer) } }
          .buttonStyle(.borderedProminent)
      }
    case .failed:
      Image(systemName: "exclamationmark.triangle").font(.system(size: 48)).foregroundStyle(
        SysColors.error)
      Text(localized("The verification did not finish. Please try again.")).multilineTextAlignment(
        .center)
    }
  }

  private var matchButtons: some View {
    HStack(spacing: 12) {
      Button(localized("They don’t match"), role: .destructive) {
        Task { await viewModel.decline() }
      }
      .buttonStyle(.bordered)
      Button(localized("They match")) { Task { await viewModel.confirm() } }
        .buttonStyle(.borderedProminent)
    }
  }
}

/// The account's sessions (Flutter `device_settings`): this one first, then the others; a long press renames one.
@MainActor @Observable
public final class DevicesViewModel {
  public enum State: Equatable {
    case loading
    case loaded([DeviceSession])
    case failed(String)
  }

  public private(set) var state: State = .loading
  public private(set) var errorMessage: String?
  @ObservationIgnored private let repository: any DevicesRepository

  public init(repository: any DevicesRepository) {
    self.repository = repository
  }

  public func load() async {
    do {
      state = .loaded(try await repository.devices())
    } catch {
      state = .failed(localized("Could not load your devices."))
    }
  }

  /// The confirmation the server asks for before signing sessions out; the screen shows the web page or the password
  /// field, then calls `confirmSignOut`.
  public private(set) var pendingSignOut: (deviceIds: [String], challenge: DeviceAuthChallenge)?
  public private(set) var isSigningOut = false

  /// The other sessions, which "Sign out other devices" ends.
  public var otherDevices: [DeviceSession] {
    guard case .loaded(let devices) = state else { return [] }
    return devices.filter { !$0.isCurrent }
  }

  /// Signs sessions out; when the server asks for a confirmation, it waits in `pendingSignOut`.
  public func signOut(_ devices: [DeviceSession]) async {
    let ids = devices.filter { !$0.isCurrent }.map(\.id)
    guard !ids.isEmpty else { return }
    await signOut(ids, auth: nil)
  }

  /// Sends the user's confirmation for `pendingSignOut`: `password`, or none after the web page.
  public func confirmSignOut(password: String? = nil) async {
    guard let pending = pendingSignOut else { return }
    pendingSignOut = nil
    let auth: DeviceAuth =
      if let password { .password(password, session: pending.challenge.session) } else {
        .confirmedOnWeb(session: pending.challenge.session)
      }
    await signOut(pending.deviceIds, auth: auth)
  }

  public func cancelSignOut() { pendingSignOut = nil }

  private func signOut(_ ids: [String], auth: DeviceAuth?) async {
    errorMessage = nil
    isSigningOut = true
    defer { isSigningOut = false }
    do {
      switch try await repository.signOut(deviceIds: ids, auth: auth) {
      case .done:
        await load()
      case .needsConfirmation(let challenge):
        if auth != nil || (challenge.webURL == nil && !challenge.acceptsPassword) {
          errorMessage = localized("Could not confirm it is you. Please try again.")
        } else {
          pendingSignOut = (ids, challenge)
        }
      }
    } catch {
      errorMessage = localized("Could not sign the device out.")
    }
  }

  /// Renames a session; an empty name is ignored.
  public func rename(_ device: DeviceSession, to name: String) async {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    errorMessage = nil
    do {
      try await repository.rename(deviceId: device.id, to: name)
      await load()
    } catch {
      errorMessage = localized("Could not rename the device.")
    }
  }
}

struct DevicesScreen: View {
  let viewModel: DevicesViewModel
  @State private var renaming: DeviceSession?
  @State private var newName = ""
  @State private var confirmingSignOut: [DeviceSession]?
  @State private var password = ""

  var body: some View {
    Group {
      switch viewModel.state {
      case .loading:
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let message):
        ContentUnavailableView(message, systemImage: "exclamationmark.triangle")
      case .loaded(let devices):
        List {
          ForEach(devices) { device in
            HStack(spacing: 12) {
              Image(systemName: icon(for: device))
                .font(.system(size: 22))
                .foregroundStyle(SysColors.primary)
                .frame(width: 32)
              VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                Text(detail(for: device))
                  .font(.footnote)
                  .foregroundStyle(SysColors.textSecondary)
              }
            }
            .contextMenu {
              Button(localized("Rename"), systemImage: "pencil") {
                newName = device.name
                renaming = device
              }
            }
            .swipeActions {
              if !device.isCurrent {
                Button(localized("Sign Out"), role: .destructive) { confirmingSignOut = [device] }
              }
              Button(localized("Rename")) {
                newName = device.name
                renaming = device
              }
              .tint(SysColors.primary)
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
          }
          if viewModel.otherDevices.count > 1 {
            Section {
              Button(localized("Sign out of all other devices"), role: .destructive) {
                confirmingSignOut = viewModel.otherDevices
              }
              .disabled(viewModel.isSigningOut)
            }
          }
          if let message = viewModel.errorMessage {
            Text(message).foregroundStyle(SysColors.error)
          }
        }
        .refreshable { await viewModel.load() }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: devices)
        .overlay { if viewModel.isSigningOut { ProgressView().controlSize(.large) } }
      }
    }
    .navigationTitle(localized("Devices"))
    .task { await viewModel.load() }
    .confirmationDialog(
      confirmingSignOut.map {
        $0.count == 1
          ? localized("Sign out \($0[0].name)?") : localized("Sign out of \($0.count) devices?")
      } ?? "",
      isPresented: Binding(
        get: { confirmingSignOut != nil }, set: { if !$0 { confirmingSignOut = nil } }),
      titleVisibility: .visible
    ) {
      Button(localized("Sign Out"), role: .destructive) {
        if let devices = confirmingSignOut { Task { await viewModel.signOut(devices) } }
      }
    } message: {
      Text(
        localized(
          "Those devices will no longer receive messages, and lose access to encrypted ones."))
    }
    .sheet(
      isPresented: Binding(
        get: { viewModel.pendingSignOut?.challenge.webURL != nil },
        set: { if !$0 { Task { await viewModel.confirmSignOut() } } })
    ) {
      if let url = viewModel.pendingSignOut?.challenge.webURL {
        SafariView(url: url).ignoresSafeArea()
      }
    }
    .alert(
      localized("Confirm it is you"),
      isPresented: Binding(
        get: {
          viewModel.pendingSignOut.map {
            $0.challenge.webURL == nil && $0.challenge.acceptsPassword
          }
            ?? false
        },
        set: { if !$0 { password = "" } })
    ) {
      SecureField(localized("Password"), text: $password)
      Button(localized("Cancel"), role: .cancel) { viewModel.cancelSignOut() }
      Button(localized("Sign Out"), role: .destructive) {
        let typed = password
        password = ""
        Task { await viewModel.confirmSignOut(password: typed) }
      }
    } message: {
      Text(localized("Enter your account password to sign the devices out."))
    }
    .alert(
      localized("Rename device"),
      isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    ) {
      TextField(localized("Name"), text: $newName)
      Button(localized("Cancel"), role: .cancel) {}
      Button(localized("Save")) {
        if let device = renaming { Task { await viewModel.rename(device, to: newName) } }
      }
    } message: {
      Text(localized("Other people can see this name."))
    }
  }

  private func icon(for device: DeviceSession) -> String {
    if device.isCurrent { return "iphone" }
    let name = device.name.lowercased()
    if name.contains("iphone") || name.contains("ios") || name.contains("android") {
      return "iphone"
    }
    if name.contains("web") || name.contains("chrome") || name.contains("firefox") {
      return "globe"
    }
    return "desktopcomputer"
  }

  private func detail(for device: DeviceSession) -> String {
    if device.isCurrent { return localized("This device") }
    guard let lastSeen = device.lastSeen else { return device.id }
    return localized("Last seen \(lastSeen.formatted(.relative(presentation: .named)))")
  }
}

/// The server's single sign-on confirmation page, in Safari inside the app; closing it sends the confirmation.
struct SafariView: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> SFSafariViewController {
    SFSafariViewController(url: url)
  }

  func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
