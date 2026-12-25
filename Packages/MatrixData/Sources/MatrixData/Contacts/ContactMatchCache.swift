import CryptoKit
import Domain
import Foundation

public final class ContactMatchCache: @unchecked Sendable {
  struct Pass: Codable, Equatable {
    let startedAt: Date
    let done: Set<String>
  }

  struct Record: Codable, Equatable {
    let server: String
    let pepper: String
    let fullPassAt: Date
    let historyToken: Data?
    let answers: [String: String]
    var unfinished: Pass?
  }

  struct Generation: Equatable {
    let everyone: Int
    let account: Int
  }

  private let directory: URL
  private let lock = NSLock()
  private var everyone = 0
  private var accounts: [String: Int] = [:]

  public init(container: URL) {
    directory = container.appending(
      path: "Library/Application Support/TwakeChat/ContactMatches", directoryHint: .isDirectory)
  }

  public func remove(_ userId: String) {
    lock.withLock {
      accounts[userId, default: 0] += 1
      try? FileManager.default.removeItem(at: file(userId))
    }
  }

  public func sessionChanged(_ change: SessionChange) {
    if case .signedOut(let userId) = change { remove(userId) }
  }

  func visibilityChanged(to visibility: ContactsVisibility, of userId: String) {
    if visibility == .nobody { remove(userId) }
  }

  func termsChecked(_ status: IdentityServerStatus, of userId: String) {
    if case .needsConsent = status { remove(userId) }
  }

  func discard(_ userId: String, ifStill generation: Generation) {
    lock.withLock {
      if generation == current(userId) {
        try? FileManager.default.removeItem(at: file(userId))
      }
    }
  }

  public func removeAll() {
    lock.withLock {
      everyone += 1
      try? FileManager.default.removeItem(at: directory)
    }
  }

  func generation(of userId: String) -> Generation {
    lock.withLock { current(userId) }
  }

  func record(of userId: String) -> Record? {
    lock.withLock {
      guard let data = try? Data(contentsOf: file(userId)) else { return nil }
      return try? JSONDecoder().decode(Record.self, from: data)
    }
  }

  func save(_ record: Record, of userId: String, ifStill generation: Generation) {
    lock.withLock {
      guard generation == current(userId), let data = try? JSONEncoder().encode(record) else {
        return
      }
      var folder = directory
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? folder.setResourceValues(values)
      try? data.write(to: file(userId), options: [.atomic, .completeFileProtection])
    }
  }

  func file(_ userId: String) -> URL {
    let name = SHA256.hash(data: Data(userId.utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appending(path: "\(name).json", directoryHint: .notDirectory)
  }

  private func current(_ userId: String) -> Generation {
    Generation(everyone: everyone, account: accounts[userId] ?? 0)
  }
}
