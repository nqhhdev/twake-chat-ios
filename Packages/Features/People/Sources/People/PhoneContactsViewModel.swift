import Domain
import Foundation
import Observation

@MainActor @Observable
public final class PhoneContactsViewModel {
  public enum State: Equatable {
    case hidden
    case askPermission
    case denied
    case needsConsent(IdentityConsent)
    case loading
    case loaded
    case failed
  }

  public struct Entry: Equatable, Identifiable, Sendable {
    public let contact: AddressBookContact
    public let address: ContactAddress
    public let userId: String?

    public var id: String { "\(contact.id)|\(address.id)" }
  }

  public private(set) var state: State = .hidden
  public private(set) var onMatrix: [Entry] = []
  public private(set) var invitable: [Entry] = []

  @ObservationIgnored public var regionCode: String? = Locale.current.region?.identifier
  @ObservationIgnored private let addressBook: any AddressBook
  @ObservationIgnored private let identity: (any IdentityRepository)?
  @ObservationIgnored private var snapshot: Snapshot?
  @ObservationIgnored private var shown: ContactMatches?
  @ObservationIgnored private var running: Task<Void, Never>?

  public init(addressBook: any AddressBook, identity: (any IdentityRepository)?) {
    self.addressBook = addressBook
    self.identity = identity
  }

  public func load() async {
    await queued { await self.load(isUserRefresh: false) }
  }

  public func refresh() async {
    await queued { await self.load(isUserRefresh: true) }
  }

  private func queued(_ work: @escaping @MainActor @Sendable () async -> Void) async {
    let previous = running
    let task = Task {
      await previous?.value
      if !Task.isCancelled { await work() }
    }
    running = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func load(isUserRefresh: Bool) async {
    guard let identity else { return }
    let access = await addressBook.access()
    var request: ContactMatchRequest?
    var cached = ContactMatches()
    if access == .granted || access == .limited {
      let read = await read(access)
      cached = await identity.cachedContactMatches(read)
      if !cached.answered.isEmpty {
        await show(cached)
        state = .loaded
      }
      request = read
      request?.isUserRefresh = isUserRefresh
    } else {
      await identity.forgetContactMatches()
      clearRows()
      snapshot = nil
    }
    let status = await identity.status()
    switch status {
    case .unavailable:
      if let request, !(await identity.cachedContactMatches(request)).answered.isEmpty { return }
      clearRows()
      state = .hidden
    case .needsConsent(let server, let policies) where request != nil:
      clearRows()
      state = .needsConsent(IdentityConsent(server: server, policies: policies))
    case .needsConsent, .ready:
      if let request {
        await match(identity, request, since: cached.historyToken)
      } else {
        state = access == .notDetermined ? .askPermission : .denied
      }
    }
  }

  public func allowAccess() async {
    guard state == .askPermission else { return }
    state = await addressBook.requestAccess() ? .hidden : .denied
    if state == .hidden { await load() }
  }

  public func acceptConsent() async {
    await queued { await self.accept() }
  }

  private func accept() async {
    guard case .needsConsent(let consent) = state, let identity else { return }
    state = .loading
    do {
      try await identity.acceptTerms(consent.policies)
    } catch {
      state = .needsConsent(consent)
      return
    }
    let request = await read(await addressBook.access())
    let cached = await identity.cachedContactMatches(request)
    await match(identity, request, since: cached.historyToken)
  }

  public func filtered(_ entries: [Entry], by query: String) -> [Entry] {
    let text = query.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return entries }
    return entries.filter {
      $0.contact.name.localizedStandardContains(text)
        || $0.address.address.localizedStandardContains(text)
    }
  }

  private func read(_ access: AddressBookAccess) async -> ContactMatchRequest {
    let token = await addressBook.historyToken()
    let isLimited = access == .limited
    if !isLimited, let token, let snapshot, snapshot.request.historyToken == token,
      snapshot.regionCode == regionCode
    {
      return snapshot.request
    }
    let contacts = await addressBook.contacts()
    let pairs = await Self.pairs(contacts, regionCode: regionCode)
    let request = ContactMatchRequest(
      addresses: pairs.map(\.address), historyToken: token, isLimitedAccess: isLimited)
    snapshot = Snapshot(request: request, regionCode: regionCode, pairs: pairs)
    shown = nil
    return request
  }

  private func match(
    _ identity: any IdentityRepository, _ request: ContactMatchRequest, since token: Data?
  ) async {
    if state != .loaded { state = .loading }
    var request = request
    if let token, token != request.historyToken {
      request.isFullPass = await addressBook.historyExpired(since: token)
    }
    do {
      let matches = try await identity.matchContacts(request) { [weak self] page in
        await self?.showPage(page)
      }
      await show(matches)
      state = .loaded
    } catch .termsNotAccepted {
      guard case .needsConsent(let server, let policies) = await identity.status() else {
        state = .failed
        return
      }
      clearRows()
      state = .needsConsent(IdentityConsent(server: server, policies: policies))
    } catch {
      if state != .loaded { state = .failed }
    }
  }

  private func showPage(_ page: ContactMatches) async {
    let kept = shown?.userIds.filter { !page.answered.contains($0.key) } ?? [:]
    await show(
      ContactMatches(
        answered: page.answered.union(shown?.answered ?? []),
        userIds: page.userIds.merging(kept) { new, _ in new }))
    state = .loaded
  }

  private func show(_ matches: ContactMatches) async {
    guard let snapshot, shown?.answered != matches.answered || shown?.userIds != matches.userIds
    else { return }
    let rows = await Self.rows(snapshot.pairs, matches)
    onMatrix = rows.onMatrix
    invitable = rows.invitable
    shown = matches
  }

  private func clearRows() {
    onMatrix = []
    invitable = []
    shown = nil
  }

  private struct Pair: Sendable {
    let contact: AddressBookContact
    let address: ContactAddress
  }

  private struct Snapshot {
    let request: ContactMatchRequest
    let regionCode: String?
    let pairs: [Pair]
  }

  @concurrent private nonisolated static func pairs(
    _ contacts: [AddressBookContact], regionCode: String?
  ) async -> [Pair] {
    contacts.flatMap { contact in
      contact.addresses(regionCode: regionCode).map { Pair(contact: contact, address: $0) }
    }
  }

  @concurrent private nonisolated static func rows(
    _ pairs: [Pair], _ matches: ContactMatches
  ) async -> (onMatrix: [Entry], invitable: [Entry]) {
    var matched: [Entry] = []
    var seenUsers = Set<String>()
    var unanswered = Set<String>()
    for pair in pairs {
      guard matches.answered.contains(pair.address) else {
        unanswered.insert(pair.contact.id)
        continue
      }
      guard let userId = matches.userIds[pair.address], seenUsers.insert(userId).inserted else {
        continue
      }
      matched.append(Entry(contact: pair.contact, address: pair.address, userId: userId))
    }
    var handled = Set(matched.map(\.contact.id)).union(unanswered)
    var others: [Entry] = []
    for pair in pairs {
      guard handled.insert(pair.contact.id).inserted else { continue }
      others.append(Entry(contact: pair.contact, address: pair.address, userId: nil))
    }
    return (matched.sorted(by: byName), others.sorted(by: byName))
  }

  private nonisolated static func byName(_ first: Entry, _ second: Entry) -> Bool {
    first.contact.name.localizedCompare(second.contact.name) == .orderedAscending
  }
}
