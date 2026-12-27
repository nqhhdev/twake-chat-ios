import Domain
import Foundation
import Observation

/// The signed-in state: the user id and the log-out action. The app shows the chat list for it (TWAK-66) and wires the
/// chat list's Log out button to `logOut()`.
@MainActor @Observable
public final class SignedInViewModel {
  public let userId: String

  /// The name the Settings tab shows: the Matrix id's localpart until the profile is loaded (`@alice:example.org`
  /// shows "alice").
  public var displayName: String {
    let localpart = userId.dropFirst(userId.hasPrefix("@") ? 1 : 0).split(separator: ":").first
    return localpart.map(String.init) ?? userId
  }
  public private(set) var isLoggingOut = false
  /// Shown when logout failed and the session is still saved on this device.
  public private(set) var errorMessage: String?

  @ObservationIgnored private let repository: any AuthenticationRepository
  @ObservationIgnored private let webAuthenticator: any WebAuthenticator
  @ObservationIgnored private let ssoLogoutURL: URL?
  @ObservationIgnored private let onLoggedOut: @MainActor () -> Void
  @ObservationIgnored private let onServerNotInformed: @MainActor () -> Void

  /// - Parameters:
  ///   - webAuthenticator: Opens the SSO logout page after a token (SSO) sign-in.
  public init(
    session: UserSession, repository: any AuthenticationRepository,
    webAuthenticator: any WebAuthenticator, onLoggedOut: @escaping @MainActor () -> Void,
    onServerNotInformed: @escaping @MainActor () -> Void = {}
  ) {
    self.userId = session.userId
    self.repository = repository
    self.webAuthenticator = webAuthenticator
    self.ssoLogoutURL = session.authenticationIssuer.flatMap(
      SignInConfiguration.ssoLogoutURL(issuer:))
    self.onLoggedOut = onLoggedOut
    self.onServerNotInformed = onServerNotInformed
  }

  /// Logs out of Matrix, then, after a token (SSO) sign-in, opens the SSO logout page as the Flutter app's
  /// `tryLogoutSso` does. The page's result does not matter: closing it or a failure still ends on TwakeWelcome.
  public func logOut(savingKeys: Bool = true) async {
    guard !isLoggingOut else { return }
    isLoggingOut = true
    defer { isLoggingOut = false }
    errorMessage = nil
    var isServerInformed = true
    do {
      if savingKeys {
        try await repository.logout()
      } else {
        try await repository.logoutWithoutSavingKeys()
      }
    } catch AuthenticationError.serverNotInformed {
      isServerInformed = false
    } catch {
      errorMessage = localized("Could not log out. Please try again.")
      return
    }
    if let ssoLogoutURL {
      _ = try? await webAuthenticator.authenticate(
        url: ssoLogoutURL, callbackScheme: SignInConfiguration.callbackScheme)
    }
    if !isServerInformed { onServerNotInformed() }
    onLoggedOut()
  }
}
