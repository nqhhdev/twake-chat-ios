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
  private let start: @MainActor (PersonCall) -> Void
  private var isCalling = false

  public init(
    ownUserId: String, people: any PeopleRepository,
    callsAvailable: @escaping @Sendable () async -> Bool,
    start: @escaping @MainActor (PersonCall) -> Void
  ) {
    self.ownUserId = ownUserId
    self.people = people
    self.callsAvailable = callsAvailable
    self.start = start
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
    start(PersonCall(roomId: roomId, name: person.name, isVoice: isVoice ? true : nil))
  }
}
