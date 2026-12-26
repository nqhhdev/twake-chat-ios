import Foundation

public struct WidgetBadgeReload: Sendable {
  public static let interval: TimeInterval = 15
  static let timeKey = "widget.badgeReload.time"
  static let owedKey = "widget.badgeReload.owed"

  private let suiteName: String
  private let now: @Sendable () -> Date
  private let reload: @Sendable () -> Void

  public init(
    suiteName: String = AppGroupContainer.defaultGroupIdentifier,
    now: @escaping @Sendable () -> Date = { Date() },
    reload: @escaping @Sendable () -> Void
  ) {
    self.suiteName = suiteName
    self.now = now
    self.reload = reload
  }

  public func record(_ count: Int, for slot: AccountSlot, in badges: AccountBadges) {
    let before = badges.recorded(for: slot)
    badges.record(count, for: slot)
    guard let defaults = SharedDefaults.open(suiteName),
      badges.recorded(for: slot) != before || defaults.bool(forKey: Self.owedKey)
    else { return }
    let time = now().timeIntervalSince1970
    if let last = defaults.object(forKey: Self.timeKey) as? Double,
      abs(time - last) < Self.interval
    {
      defaults.set(true, forKey: Self.owedKey)
      return
    }
    defaults.set(time, forKey: Self.timeKey)
    defaults.removeObject(forKey: Self.owedKey)
    reload()
  }
}
