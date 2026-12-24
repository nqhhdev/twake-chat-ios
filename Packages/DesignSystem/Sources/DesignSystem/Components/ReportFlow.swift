import SwiftUI

public enum ReportOutcome: Sendable, Equatable {
  case sent
  case unsupported
  case failed
}

public enum ReportStepKind: Sendable, Equatable {
  case leave
  case decline
  case block
}

public struct ReportStep {
  public let kind: ReportStepKind
  let perform: @MainActor () async -> Bool

  public init(_ kind: ReportStepKind, perform: @escaping @MainActor () async -> Bool) {
    self.kind = kind
    self.perform = perform
  }
}

public struct ReportChoice: Identifiable {
  public let label: String
  public var isOn: Bool
  let step: ReportStep

  public var id: String { label }

  public init(_ label: String, isOn: Bool, step: ReportStep) {
    self.label = label
    self.isOn = isOn
    self.step = step
  }
}

@MainActor @Observable
public final class ReportFlow: Identifiable {
  public let title: String
  public var reason = ""
  public var choices: [ReportChoice]
  public private(set) var isWorking = false
  public private(set) var isSent = false
  public private(set) var isDone = false
  public private(set) var isUnsupported = false
  public private(set) var errorMessage: String?

  private var pending: [ReportStep] = []
  private let steps: [ReportStep]
  private let send: @MainActor (String) async -> ReportOutcome

  public init(
    title: String, steps: [ReportStep] = [], choices: [ReportChoice] = [],
    send: @escaping @MainActor (String) async -> ReportOutcome
  ) {
    self.title = title
    self.steps = steps
    self.choices = choices
    self.send = send
  }

  public var actionTitle: String {
    guard isSent else { return localized("Report") }
    switch pending.first?.kind {
    case .leave: return localized("Leave")
    case .decline: return localized("Decline")
    case .block: return localized("Block")
    case nil: return localized("Report")
    }
  }

  public func submit() async {
    guard !isWorking, !isDone, !isUnsupported else { return }
    isWorking = true
    defer { isWorking = false }
    errorMessage = nil
    if !isSent {
      switch await send(reason.trimmingCharacters(in: .whitespacesAndNewlines)) {
      case .sent:
        isSent = true
        pending = steps + choices.filter(\.isOn).map(\.step)
      case .unsupported:
        isUnsupported = true
        errorMessage = localized("Your server does not accept this kind of report.")
        return
      case .failed:
        errorMessage = localized("Could not send the report. Please try again.")
        return
      }
    }
    while let step = pending.first {
      guard await step.perform() else {
        errorMessage = Self.failure(step.kind)
        return
      }
      pending.removeFirst()
    }
    isDone = true
  }

  private static func failure(_ kind: ReportStepKind) -> String {
    switch kind {
    case .leave: localized("The report was sent, but you could not leave the chat.")
    case .decline: localized("The report was sent, but the invitation could not be declined.")
    case .block: localized("The report was sent, but the person could not be blocked.")
    }
  }
}
