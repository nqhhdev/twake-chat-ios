import Domain
import Observation

@MainActor @Observable
public final class RoomPublicationViewModel {
  public private(set) var publication: RoomPublication?
  public private(set) var errorMessage: String?
  public private(set) var isChanging = false
  public private(set) var loadFailed = false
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
    do {
      let loaded = try await repository.publication(roomId: roomId)
      guard load == latestLoad else { return }
      loadFailed = false
      show(loaded)
    } catch {
      guard load == latestLoad else { return }
      loadFailed = true
    }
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
    publication?.listing = listed ? .listed : .unlisted
    do {
      try await repository.setListed(listed, roomId: roomId)
    } catch {
      publication?.listing = previous
      errorMessage = localized(
        "Could not change the directory listing. The server may not allow it.")
    }
    isChanging = false
    await load()
  }

  public var canSaveAddress: Bool {
    guard let publication, !typedLocalPart.isEmpty else { return false }
    return publication.address
      != RoomAddress.alias(localPart: typedLocalPart, serverName: publication.serverName)
  }

  private var typedLocalPart: String {
    addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public func saveAddress() async {
    guard !isChanging, canSaveAddress, let serverName = publication?.serverName else { return }
    let localPart = typedLocalPart
    guard RoomAddress.hasValidCharacters(localPart) else {
      errorMessage = localized("Use lowercase letters, digits, dots, dashes and underscores.")
      return
    }
    guard !RoomAddress.isTooLong(localPart: localPart, serverName: serverName) else {
      errorMessage = localized("This address is too long.")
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
      await finishFailedWrite(localized("This address is already taken."))
      return
    } catch {
      await finishFailedWrite(localized("Could not change the address. Please try again."))
      return
    }
    publication?.address = localPart.map {
      RoomAddress.alias(localPart: $0, serverName: serverName)
    }
    addressDraft = localPart ?? ""
    isChanging = false
    await load()
    await onChanged()
  }

  private func finishFailedWrite(_ message: String) async {
    errorMessage = message
    isChanging = false
    await load()
  }

  private func begin() {
    isChanging = true
    latestLoad += 1
    errorMessage = nil
  }

  private func show(_ loaded: RoomPublication?) {
    if loaded?.address != publication?.address {
      addressDraft = Self.ownLocalPart(of: loaded)
    }
    publication = loaded
  }

  private static func ownLocalPart(of publication: RoomPublication?) -> String {
    guard let publication, let address = publication.address,
      let localPart = RoomAddress.localPart(of: address),
      RoomAddress.alias(localPart: localPart, serverName: publication.serverName) == address
    else { return "" }
    return localPart
  }
}
