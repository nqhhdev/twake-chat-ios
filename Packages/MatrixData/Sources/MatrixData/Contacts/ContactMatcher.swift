import Domain
import Foundation

actor ContactMatcher {
  struct Server: Sendable {
    let id: String
    let pepper: @Sendable () async throws(IdentityError) -> String
    let lookup:
      @Sendable ([String], String) async throws(IdentityError) -> IdentityService.LookupAnswer
  }

  typealias Hash = @Sendable (ContactAddress, String) -> String

  static let maxAge: TimeInterval = 60 * 60 * 24

  private let userId: String
  private let cache: ContactMatchCache
  private let now: @Sendable () -> Date
  private let hash: Hash
  private var hashes: [ContactAddress: String] = [:]
  private var hashedWith: String?

  init(
    userId: String, cache: ContactMatchCache, now: @escaping @Sendable () -> Date = { Date() },
    hash: @escaping Hash = { IdentityService.hash($0, pepper: $1) }
  ) {
    self.userId = userId
    self.cache = cache
    self.now = now
    self.hash = hash
  }

  func cached(_ request: ContactMatchRequest) -> ContactMatches {
    dropIfAccessShrank(request)
    guard let record = cache.record(of: userId) else { return ContactMatches() }
    return matches(
      record.answers, request.addresses, pepper: record.pepper, historyToken: record.historyToken)
  }

  func match(
    _ request: ContactMatchRequest, server: Server,
    onPage: @Sendable (ContactMatches) async -> Void
  ) async throws(IdentityError) -> ContactMatches {
    dropIfAccessShrank(request)
    let generation = cache.generation(of: userId)
    let stored = cache.record(of: userId).flatMap { $0.server == server.id ? $0 : nil }
    let age = stored.map { now().timeIntervalSince($0.fullPassAt) }
    var isFullPass =
      request.isFullPass || request.isUserRefresh || stored?.unfinished != nil
      || age.map { !isRecent($0) } ?? true
    let resumed = stored?.unfinished.flatMap { pass in
      !request.isUserRefresh && isRecent(now().timeIntervalSince(pass.startedAt)) ? pass : nil
    }
    let started = resumed?.startedAt ?? now()
    var pepper: String
    if let stored, !isFullPass {
      pepper = stored.pepper
    } else {
      do {
        pepper = try await server.pepper()
      } catch {
        if error == .unavailable { cache.discard(userId, ifStill: generation) }
        throw error
      }
    }
    var seen = Set<ContactAddress>()
    let addresses = request.addresses.filter { seen.insert($0).inserted }

    attempts: for _ in 0..<2 {
      var answers: [String: String] = [:]
      var done = Set<String>()
      if let stored, stored.pepper == pepper {
        done = resumed?.done ?? []
        for address in addresses {
          let key = hashed(address, pepper: pepper)
          answers[key] = stored.answers[key]
        }
      }
      let pending = addresses.filter {
        let key = hashed($0, pepper: pepper)
        return isFullPass ? !done.contains(key) : answers[key] == nil
      }
      var answeredNow = false
      for start in stride(from: 0, to: pending.count, by: IdentityServerProxy.lookupBatch) {
        let end = min(start + IdentityServerProxy.lookupBatch, pending.count)
        let batch = pending[start..<end].map { hashed($0, pepper: pepper) }
        let answer: IdentityService.LookupAnswer
        do {
          answer = try await server.lookup(batch, pepper)
        } catch {
          if answeredNow {
            let partial = ContactMatchCache.Record(
              server: server.id, pepper: pepper,
              fullPassAt: stored?.fullPassAt ?? .distantPast, historyToken: stored?.historyToken,
              answers: answers,
              unfinished: isFullPass
                ? ContactMatchCache.Pass(startedAt: started, done: done) : nil)
            cache.save(partial, of: userId, ifStill: generation)
          }
          throw error
        }
        switch answer {
        case .mappings(let mappings):
          for key in batch { answers[key] = mappings[key] ?? "" }
          done.formUnion(batch)
          answeredNow = true
        case .invalidPepper:
          cache.discard(userId, ifStill: generation)
          pepper = try await server.pepper()
          isFullPass = true
          continue attempts
        }
        await onPage(
          matches(answers, addresses, pepper: pepper, historyToken: request.historyToken))
      }
      let record = ContactMatchCache.Record(
        server: server.id, pepper: pepper,
        fullPassAt: isFullPass ? started : stored?.fullPassAt ?? started,
        historyToken: request.historyToken, answers: answers)
      if record != stored { cache.save(record, of: userId, ifStill: generation) }
      return matches(answers, addresses, pepper: pepper, historyToken: request.historyToken)
    }
    throw .requestFailed
  }

  private func isRecent(_ age: TimeInterval) -> Bool {
    (0..<Self.maxAge).contains(age)
  }

  private func dropIfAccessShrank(_ request: ContactMatchRequest) {
    guard request.isLimitedAccess, let record = cache.record(of: userId) else { return }
    let visible = Set(request.addresses.map { hashed($0, pepper: record.pepper) })
    if !visible.isSuperset(of: record.answers.keys) { cache.remove(userId) }
  }

  private func hashed(_ address: ContactAddress, pepper: String) -> String {
    if hashedWith != pepper {
      hashes = [:]
      hashedWith = pepper
    }
    if let known = hashes[address] { return known }
    let fresh = hash(address, pepper)
    hashes[address] = fresh
    return fresh
  }

  private func matches(
    _ answers: [String: String], _ addresses: [ContactAddress], pepper: String, historyToken: Data?
  ) -> ContactMatches {
    var answered = Set<ContactAddress>()
    var userIds: [ContactAddress: String] = [:]
    for address in addresses {
      guard let userId = answers[hashed(address, pepper: pepper)] else { continue }
      answered.insert(address)
      if !userId.isEmpty { userIds[address] = userId }
    }
    return ContactMatches(answered: answered, userIds: userIds, historyToken: historyToken)
  }
}
