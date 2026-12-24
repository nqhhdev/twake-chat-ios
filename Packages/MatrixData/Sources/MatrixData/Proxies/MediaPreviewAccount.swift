import Domain
import Foundation
import MatrixRustSDK

protocol MediaPreviewAccount: Sendable {
  func content(ofType type: String) async throws -> String?
  func setContent(_ content: String, ofType type: String) async throws
}

enum MediaPreviewChange: Sendable, Equatable {
  case previews(Domain.MediaPreviews)
  case inviteAvatars(Bool)

  var key: String {
    switch self {
    case .previews: MediaPreviewDocument.previewsKey
    case .inviteAvatars: MediaPreviewDocument.avatarsKey
    }
  }

  var value: String {
    switch self {
    case .previews(.always): "on"
    case .previews(.privateChats): "private"
    case .previews(.never): "off"
    case .inviteAvatars(let shows): shows ? "on" : "off"
    }
  }

  func apply(to config: inout Domain.MediaPreviewConfig) {
    switch self {
    case .previews(let previews): config.previews = previews
    case .inviteAvatars(let shows): config.showsInviteAvatars = shows
    }
  }
}

enum MediaPreviewDocument {
  static let stableType = "m.media_preview_config"
  static let unstableType = "io.element.msc4278.media_preview_config"
  static let previewsKey = "media_previews"
  static let avatarsKey = "invite_avatars"

  static func object(_ content: String?) -> [String: Any] {
    guard let content,
      let object = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any]
    else { return [:] }
    return object
  }

  static func setting(_ change: MediaPreviewChange, in content: String?) -> String {
    var object = object(content)
    object[change.key] = change.value
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
  }

  static func config(_ content: String?) -> Domain.MediaPreviewConfig {
    let object = object(content)
    let previews: Domain.MediaPreviews =
      switch object[previewsKey] as? String {
      case "private": .privateChats
      case "off": .never
      default: .always
      }
    return Domain.MediaPreviewConfig(
      previews: previews, showsInviteAvatars: object[avatarsKey] as? String != "off")
  }

  static func current(in account: any MediaPreviewAccount) async throws
    -> Domain.MediaPreviewConfig
  {
    if let stable = try await account.content(ofType: stableType) { return config(stable) }
    return config(try await account.content(ofType: unstableType))
  }

  static func write(_ change: MediaPreviewChange, to account: any MediaPreviewAccount)
    async throws(SettingsError)
  {
    do {
      let stable = try await account.content(ofType: stableType)
      let unstable = try await account.content(ofType: unstableType)
      try await account.setContent(
        setting(change, in: unstable ?? stable), ofType: unstableType)
      if let stable {
        do {
          try await account.setContent(setting(change, in: stable), ofType: stableType)
        } catch {
          try? await account.setContent(unstable ?? stable, ofType: unstableType)
          throw error
        }
      }
    } catch {
      DebugLog.failure("setMediaPreviewConfig", error)
      throw .requestFailed
    }
    if let stored = try? await current(in: account) {
      var expected = stored
      change.apply(to: &expected)
      if expected != stored { throw .requestFailed }
    }
  }
}

actor MediaPreviewWriter {
  private var last: Task<Result<Void, SettingsError>, Never>?
  private(set) var accepted = 0

  func write(_ change: MediaPreviewChange, to account: any MediaPreviewAccount)
    async throws(SettingsError)
  {
    let previous = last
    let next = Task { () -> Result<Void, SettingsError> in
      _ = await previous?.value
      do throws(SettingsError) {
        try await MediaPreviewDocument.write(change, to: account)
        return .success(())
      } catch {
        return .failure(error)
      }
    }
    last = next
    accepted += 1
    try await next.value.get()
  }
}

struct PendingMediaPreview: Sendable {
  enum Resolution: Equatable {
    case use(Domain.MediaPreviewConfig?)
    case askServer(otherwise: Domain.MediaPreviewConfig)
  }

  private var account: String?
  private var held: Domain.MediaPreviewConfig?

  mutating func hold(_ config: Domain.MediaPreviewConfig, account: String) {
    self.account = account
    held = config
  }

  mutating func resolve(_ stored: Domain.MediaPreviewConfig?, account: String) -> Resolution {
    guard let held, self.account == account, stored != held else {
      release()
      return .use(stored)
    }
    return .askServer(otherwise: held)
  }

  mutating func answered(
    _ answer: Domain.MediaPreviewConfig?, asked: Domain.MediaPreviewConfig, account: String
  ) -> Domain.MediaPreviewConfig {
    if self.account == account, let held, held != asked { return held }
    guard let answer else { return asked }
    if answer != asked { release() }
    return answer
  }

  mutating func release() {
    account = nil
    held = nil
  }
}

struct HomeserverMediaPreviewAccount: MediaPreviewAccount {
  struct Unanswered: Error {}

  let client: Client

  func content(ofType type: String) async throws -> String? {
    let userId = ClientServerRequest.encode(try client.userId())
    guard
      var request = ClientServerRequest.make(
        client: client, path: "user/\(userId)/account_data/\(type)")
    else { throw Unanswered() }
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.timeoutInterval = 10
    guard let (status, data) = await ClientServerRequest.answer(request) else {
      throw Unanswered()
    }
    if status == 404 { return nil }
    guard status == 200 else { throw Unanswered() }
    return String(decoding: data, as: UTF8.self)
  }

  func setContent(_ content: String, ofType type: String) async throws {
    try await client.setAccountData(eventType: type, content: content)
  }
}
