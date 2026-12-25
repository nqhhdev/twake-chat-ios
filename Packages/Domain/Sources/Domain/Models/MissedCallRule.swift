import Foundation

public enum MissedCallRule {
  public static func isMissed(
    ringSender: String, own: OwnDeviceRingRule, pushRules: [String: Any], roomId: String, now: Date
  ) -> Bool {
    ringSender != own.userId && own.signal(now: now) == nil && !changedMembership(own)
      && !silences(pushRules, roomId: roomId)
  }

  private static func changedMembership(_ own: OwnDeviceRingRule) -> Bool {
    guard let ringSentAt = own.ringSentAt else { return false }
    return own.members.contains { $0.sender == own.userId && $0.sentAt >= ringSentAt }
  }

  private static func silences(_ pushRules: [String: Any], roomId: String) -> Bool {
    let global = pushRules["global"] as? [String: Any]
    let overrides = global?["override"] as? [[String: Any]] ?? []
    return overrides.contains { rule in
      guard rule["enabled"] as? Bool != false, let id = rule["rule_id"] as? String else {
        return false
      }
      if id == ".m.rule.master" { return true }
      guard id == roomId else { return false }
      return !(rule["actions"] as? [Any] ?? []).contains { $0 as? String == "notify" }
    }
  }
}
