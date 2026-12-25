import Domain

struct RoomAddresses: Sendable, Equatable {
  var canonical: String?
  var alternatives: [String] = []
}

protocol RoomAddressHost: Sendable {
  func addresses() async throws -> RoomAddresses
  func owner(of alias: String) async throws -> String?
  func publish(_ alias: String) async throws -> Bool
  func unpublish(_ alias: String) async throws -> Bool
  func setCanonical(_ alias: String?, alternatives: [String]) async throws
}

struct RoomAddressChange {
  let host: any RoomAddressHost
  let roomId: String
  let serverName: String

  func set(_ alias: String) async throws(RoomDetailsError) {
    let published = try await claim(alias)
    do {
      let current = try await host.addresses()
      guard current.canonical != alias else { return }
      var alternatives = current.alternatives.filter { $0 != alias }
      let old = current.canonical
      if let old, !isLocal(old), !alternatives.contains(old) { alternatives.append(old) }
      try await host.setCanonical(alias, alternatives: alternatives)
      if let old, isLocal(old), !alternatives.contains(old) {
        _ = try? await host.unpublish(old)
      }
    } catch {
      if published { _ = try? await host.unpublish(alias) }
      throw .requestFailed
    }
  }

  func remove() async throws(RoomDetailsError) {
    do {
      let current = try await host.addresses()
      guard let old = current.canonical else { return }
      let unpublished = isLocal(old) ? try await host.unpublish(old) : false
      do {
        try await host.setCanonical(
          nil, alternatives: current.alternatives.filter { $0 != old })
      } catch {
        if unpublished { _ = try? await host.publish(old) }
        throw error
      }
    } catch {
      throw .requestFailed
    }
  }

  private func claim(_ alias: String) async throws(RoomDetailsError) -> Bool {
    if (try? await host.publish(alias)) == true { return true }
    let owner = try? await host.owner(of: alias)
    guard let owner else { throw .requestFailed }
    guard owner == roomId else { throw .addressTaken }
    return false
  }

  private func isLocal(_ alias: String) -> Bool {
    alias.hasSuffix(":\(serverName)")
  }
}
