import Domain
import Foundation

struct IncomingCallLifecycle {
  private var awaiting: [(id: UUID, ring: CallRing)] = []
  private var joined: [UUID: UUID] = [:]

  var isAwaitingJoin: Bool { !awaiting.isEmpty }

  mutating func answer(_ systemId: UUID, ring: CallRing) {
    awaiting.removeAll { $0.id == systemId }
    awaiting.append((systemId, ring))
  }

  func pendingId(roomId: String) -> UUID? {
    awaiting.last { $0.ring.roomId == roomId }?.id
  }

  func isPending(_ systemId: UUID) -> Bool {
    awaiting.contains { $0.id == systemId }
  }

  mutating func join(_ appId: UUID, roomId: String) -> UUID? {
    guard let systemId = pendingId(roomId: roomId) else { return nil }
    awaiting.removeAll { $0.id == systemId }
    joined[appId] = systemId
    return systemId
  }

  mutating func abandon(_ systemId: UUID) -> CallRing? {
    guard let index = awaiting.firstIndex(where: { $0.id == systemId }) else { return nil }
    return awaiting.remove(at: index).ring
  }

  func systemId(for appId: UUID) -> UUID {
    joined[appId] ?? appId
  }

  func appId(for systemId: UUID) -> UUID {
    joined.first { $0.value == systemId }?.key ?? systemId
  }

  func isAnswered(_ appId: UUID) -> Bool {
    joined[appId] != nil
  }

  mutating func reset() -> [CallRing] {
    let unjoined = awaiting.map(\.ring)
    awaiting.removeAll()
    joined.removeAll()
    return unjoined
  }

  mutating func end(_ appId: UUID) {
    joined.removeValue(forKey: appId)
  }
}
