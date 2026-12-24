import Foundation

public struct ForwardContent: Sendable, Equatable {
  public let eventType: String
  public let json: Data

  public init(eventType: String, json: Data) {
    self.eventType = eventType
    self.json = json
  }
}

extension ForwardContent: CustomStringConvertible, CustomDebugStringConvertible {
  public var description: String { "ForwardContent(\(eventType), <redacted>)" }

  public var debugDescription: String { description }
}
