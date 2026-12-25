import AppShared
import Foundation
import Room
import UserNotifications

struct PlayedVoiceDefaults: PlayedVoiceStore {
  static let keyPrefix = "app.twake.ios.chat.voice.played."
  static let limit = 500

  var suiteName: String?
  let account: () -> String?

  private var defaults: UserDefaults {
    suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
  }

  func ids() -> Set<String> {
    guard let userId = account() else { return [] }
    return Set(defaults.stringArray(forKey: Self.keyPrefix + userId) ?? [])
  }

  func insert(_ id: String) {
    guard let userId = account() else { return }
    let key = Self.keyPrefix + userId
    let ids = defaults.stringArray(forKey: key) ?? []
    guard !ids.contains(id) else { return }
    defaults.set(Array((ids + [id]).suffix(Self.limit)), forKey: key)
  }

  static func forget(userId: String, suiteName: String? = nil) {
    let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    defaults.removeObject(forKey: keyPrefix + userId)
  }
}

enum NowPlayingPrivacy {
  static func hidesDetails(appLockIsOn: Bool?, previews: UNShowPreviewsSetting) -> Bool {
    appLockIsOn != false || previews != .always
  }

  static func current() async -> Bool {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    return hidesDetails(
      appLockIsOn: SharedAppLock.inAppGroup().isEnabled, previews: settings.showPreviewsSetting)
  }
}

extension AppComposition {
  @MainActor
  func callCenter() -> CallCenter {
    let center = CallCenter(
      audio: AppComposition.audioSession, system: AppComposition.callSystem,
      history: CallHistoryFileStore.standard { BackupExclusion.exclude($0) })
    let registry = registry
    center.voicePlayer.nowPlaying = SystemNowPlaying()
    center.voicePlayer.hidesDetails = { await NowPlayingPrivacy.current() }
    center.voicePlayer.history = PlayedVoiceDefaults { registry.load()?.active?.userId }
    center.voicePlayer.background = SystemBackgroundAssertions()
    center.hideVoiceDetails(whenTurningOn: appLock)
    return center
  }
}

extension CallCenter {
  func hideVoiceDetails(whenTurningOn lock: AppLock) {
    lock.onChange = { [weak self] in self?.voicePlayer.privacyChanged() }
    voicePlayer.isAppLocked = { [weak lock] in lock?.isLocked == true }
  }
}
