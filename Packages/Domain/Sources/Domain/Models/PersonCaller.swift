import Foundation

public struct PersonCall: Sendable, Equatable {
  public let roomId: String
  public let name: String
  public let isVoice: Bool?

  public init(roomId: String, name: String, isVoice: Bool?) {
    self.roomId = roomId
    self.name = name
    self.isVoice = isVoice
  }
}

@MainActor
public final class PersonCaller {
  private let ownUserId: String
  private let people: any PeopleRepository
  private let callsAvailable: @Sendable () async -> Bool
  private let mayStart: @MainActor () -> Bool
  private let start: @MainActor (PersonCall) -> Void
  private var isCalling = false
  private var isStopped = false

  public init(
    ownUserId: String, people: any PeopleRepository,
    callsAvailable: @escaping @Sendable () async -> Bool,
    mayStart: @escaping @MainActor () -> Bool,
    start: @escaping @MainActor (PersonCall) -> Void
  ) {
    self.ownUserId = ownUserId
    self.people = people
    self.callsAvailable = callsAvailable
    self.mayStart = mayStart
    self.start = start
  }

  public func stop() {
    isStopped = true
  }

  public func isAvailable() async -> Bool {
    await callsAvailable()
  }

  public func canCall(_ userId: String) -> Bool {
    userId.hasPrefix("@") && userId != ownUserId
  }

  public func call(_ person: Person, isVoice: Bool) async throws(PeopleError) {
    guard canCall(person.id), !isCalling else { return }
    isCalling = true
    defer { isCalling = false }
    guard await isAvailable() else { return }
    let roomId = try await people.callableDirectChat(with: person.id)
    guard !Task.isCancelled, !isStopped, mayStart() else { return }
    start(PersonCall(roomId: roomId, name: person.name, isVoice: isVoice ? true : nil))
  }
}
