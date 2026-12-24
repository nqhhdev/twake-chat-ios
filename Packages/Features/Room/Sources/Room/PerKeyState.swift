import Observation

@MainActor
final class PerKeyState<Value: Equatable> {
  private var slots: [String: StateSlot<Value>] = [:]

  subscript(key: String) -> Value? {
    get { slot(key).value }
    set { slot(key).value = newValue }
  }

  func remove(_ key: String) {
    slots.removeValue(forKey: key)?.value = nil
  }

  func removeAll(except kept: Set<String>) {
    for key in Array(slots.keys) where !kept.contains(key) { remove(key) }
  }

  private func slot(_ key: String) -> StateSlot<Value> {
    if let slot = slots[key] { return slot }
    let slot = StateSlot<Value>()
    slots[key] = slot
    return slot
  }
}

@MainActor @Observable
private final class StateSlot<Value: Equatable> {
  var value: Value?
}
