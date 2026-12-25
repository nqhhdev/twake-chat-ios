import Foundation

extension AccountRegistry {
  public func slotsWithStores() -> [AccountSlot] {
    let accounts = AccountSlot.accountsPathComponents.reduce(containerURL) { url, component in
      url.appending(path: component)
    }
    let names =
      (try? FileManager.default.contentsOfDirectory(atPath: accounts.path(percentEncoded: false)))
      ?? []
    let extra = names.sorted()
      .filter { UUID(uuidString: $0)?.uuidString.lowercased() == $0 }
      .map(AccountSlot.init(id:))
    return ([.legacy] + extra).filter(hasStoreWithoutLinks)
  }

  public func excludeStoresFromBackup() {
    BackupExclusion.exclude(storeDirectory(for: .legacy))
    BackupExclusion.exclude(
      AccountSlot.accountsPathComponents.reduce(containerURL) { url, component in
        url.appending(path: component, directoryHint: .isDirectory)
      })
  }

  private func hasStoreWithoutLinks(_ slot: AccountSlot) -> Bool {
    let inside = storeDirectory(for: slot).pathComponents
      .dropFirst(containerURL.pathComponents.count)
    var url = containerURL
    for component in inside {
      url.append(path: component, directoryHint: .notDirectory)
      let attributes = try? FileManager.default.attributesOfItem(
        atPath: url.path(percentEncoded: false))
      guard attributes?[.type] as? FileAttributeType == .typeDirectory else { return false }
    }
    return true
  }
}
