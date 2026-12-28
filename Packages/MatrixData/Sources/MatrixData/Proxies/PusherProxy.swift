import CryptoKit
import Domain
import Foundation
import MatrixRustSDK

/// `PushRepository` on the SDK client (ADR 0006): an HTTP pusher to the Twake push gateway, the same one the Flutter
/// app registers (`app_config.dart`, `background_push.dart`), so the existing APNs set-up for the bundle identifier
/// serves both apps (ADR 0012). Nothing here logs: the token identifies the device.
public actor PusherProxy: PushRepository {
  static let productionAppId = "app.twake.ios.chat"
  static let sandboxAppId = "app.twake.ios.chat.sandbox"

  private let clientProxy: @Sendable () async -> ClientProxy?
  private let deviceName: String
  private let gatewayURL: String
  private let clock: any Clock<Duration>
  static let removalLimit: Duration = .seconds(5)
  private let removalLimit: Duration
  private var registered: PusherIdentifiers?

  /// - Parameters:
  ///   - gatewayURL: The push gateway's notify URL, from build configuration (ADR 0009).
  ///   - deviceName: How the device is named in the account's sessions, such as "Twake Chat on iPhone".
  public init(
    authentication: MatrixAuthenticationRepository, gatewayURL: String, deviceName: String
  ) {
    self.init(
      authentication: authentication, gatewayURL: gatewayURL, deviceName: deviceName,
      clock: ContinuousClock())
  }

  init(
    authentication: MatrixAuthenticationRepository, gatewayURL: String, deviceName: String,
    clock: any Clock<Duration>, removalLimit: Duration = PusherProxy.removalLimit
  ) {
    self.clock = clock
    self.removalLimit = removalLimit
    clientProxy = { await authentication.clientProxy }
    self.gatewayURL = gatewayURL
    self.deviceName = deviceName
  }

  public func register(deviceToken: Data, isProduction: Bool) async throws(PushError) {
    guard let client = await clientProxy() else { throw .notSignedIn }
    let identifiers = Self.identifiers(token: deviceToken, isProduction: isProduction)
    let userId = (try? client.userId) ?? ""
    let body = Self.pusherBody(
      pushkey: identifiers.pushkey, appId: identifiers.appId, gatewayURL: gatewayURL,
      deviceName: deviceName, clientIdentifier: Self.clientIdentifier(userId))
    guard
      let request = ClientServerRequest.make(
        client: client.client, path: "pushers/set", method: "POST", json: body),
      await ClientServerRequest.succeeds(request)
    else { throw .requestFailed }
    registered = PusherIdentifiers(pushkey: identifiers.pushkey, appId: identifiers.appId)
  }

  static func pusherBody(
    pushkey: String, appId: String, gatewayURL: String, deviceName: String,
    clientIdentifier: String
  ) -> [String: Any] {
    let payload =
      (try? JSONSerialization.jsonObject(
        with: Data(defaultPayload(clientIdentifier: clientIdentifier).utf8))) ?? [:]
    return [
      "pushkey": pushkey, "kind": "http", "app_id": appId, "app_display_name": "Twake Chat",
      "device_display_name": deviceName, "lang": "en", "append": true,
      "data": ["url": gatewayURL, "format": "event_id_only", "default_payload": payload],
    ]
  }

  public func unregister() async {
    guard let removed = registered, let client = await clientProxy() else { return }
    registered = nil
    guard
      let request = ClientServerRequest.make(
        client: client.client, path: "pushers/set", method: "POST",
        json: ["pushkey": removed.pushkey, "app_id": removed.appId, "kind": NSNull()])
    else { return }
    try? await ServerAnswer.wait(within: removalLimit, clock: clock) {
      _ = await ClientServerRequest.succeeds(request)
    }
  }

  /// The pushkey is the APNs token in base64, as Sygnal's APNs pushkin expects and the Flutter app sends; Debug builds
  /// use the sandbox app.
  static func identifiers(token: Data, isProduction: Bool) -> (pushkey: String, appId: String) {
    (token.base64EncodedString(), isProduction ? productionAppId : sandboxAppId)
  }

  /// The payload the gateway sends: a mutable alert, so a notification service extension can replace it with the
  /// decrypted message, and the account the push is for.
  static func defaultPayload(clientIdentifier: String) -> String {
    let payload: [String: Any] = [
      "aps": [
        "mutable-content": 1, "content-available": 1, "badge": 1, "sound": "default",
        "alert": ["loc-key": "newMessageInTwake", "loc-args": [String]()],
      ],
      "pusher_notification_client_identifier": clientIdentifier,
    ]
    let data =
      (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
    return String(decoding: data, as: UTF8.self)
  }

  /// Names the account in a push without revealing its Matrix id: the SHA-256 of the id, in hex.
  public static func clientIdentifier(_ userId: String) -> String {
    SHA256.hash(data: Data(userId.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}
