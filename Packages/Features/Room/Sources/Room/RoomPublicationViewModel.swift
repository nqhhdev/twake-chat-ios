import Domain
import Observation

@MainActor @Observable
public final class RoomPublicationViewModel {
  public private(set) var publication: RoomPublication?
  public private(set) var errorMessage: String?
  public private(set) var isChanging = false
  public var addressDraft = ""

  @ObservationIgnored private let repository: any RoomDetailsRepository
  @ObservationIgnored private let roomId: String
  @ObservationIgnored private let onChanged: @MainActor () async -> Void
  @ObservationIgnored private var latestLoad = 0

  public init(
    repository: any RoomDetailsRepository, roomId: String,
    onChanged: @escaping @MainActor () async -> Void
  ) {
    self.repository = repository
    self.roomId = roomId
    self.onChanged = onChanged
  }

  public func load() async {
    guard !isChanging else { return }
    latestLoad += 1
    let load = latestLoad
    let loaded = await repository.publication(roomId: roomId)
    guard load == latestLoad, !isChanging else { return }
    show(loaded)
  }

  public func offersListing(for details: RoomDetails) -> Bool {
    !details.isEncrypted && (details.joinRule == .public || details.joinRule == .knock)
  }

  public func showsListing(for details: RoomDetails) -> Bool {
    guard let publication else { return false }
    return offersListing(for: details) || publication.listing == .listed
  }

  public func showsAddress(for details: RoomDetails) -> Bool {
    guard let publication else { return false }
    return offersListing(for: details) || publication.address != nil
  }

  public func setListed(_ listed: Bool, for details: RoomDetails) async {
    guard !isChanging, let previous = publication?.listing, previous != .unknown,
      (previous == .listed) != listed, !listed || offersListing(for: details)
    else { return }
    begin()
    defer { isChanging = false }
    publication?.listing = listed ? .listed : .unlisted
    do {
      try await repository.setListed(listed, roomId: roomId)
    } catch {
      publication?.listing = previous
      errorMessage = localized(
        "Could not change the directory listing. The server may not allow it.")
      return
    }
    if let fresh = await repository.publication(roomId: roomId), fresh.listing != .unknown {
      show(fresh)
    }
  }

  public func saveAddress() async {
    guard !isChanging, let serverName = publication?.serverName else { return }
    let localPart = addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard RoomAddress.isValid(localPart: localPart, serverName: serverName) else {
      errorMessage = localized("Use lowercase letters, digits, dots, dashes and underscores.")
      return
    }
    await changeAddress(to: localPart, serverName: serverName)
  }

  public func removeAddress() async {
    guard !isChanging, let publication, publication.address != nil else { return }
    await changeAddress(to: nil, serverName: publication.serverName)
  }

  private func changeAddress(to localPart: String?, serverName: String) async {
    begin()
    do {
      try await repository.setAddress(localPart, roomId: roomId)
    } catch RoomDetailsError.addressTaken {
      isChanging = false
      errorMessage = localized("This address is already taken.")
      return
    } catch {
      isChanging = false
      errorMessage = localized("Could not change the address. Please try again.")
      return
    }
    publication?.address = localPart.map {
      RoomAddress.alias(localPart: $0, serverName: serverName)
    }
    addressDraft = localPart ?? ""
    isChanging = false
    await onChanged()
  }

  private func begin() {
    isChanging = true
    latestLoad += 1
    errorMessage = nil
  }

  private func show(_ loaded: RoomPublication?) {
    if loaded?.address != publication?.address {
      addressDraft = loaded?.address.flatMap(RoomAddress.localPart) ?? ""
    }
    publication = loaded
  }
}
