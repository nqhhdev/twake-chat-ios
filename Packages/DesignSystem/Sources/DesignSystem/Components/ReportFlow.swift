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
  private let leaveNotes: [String]
  public private(set) var isWorking = false
  public private(set) var isSent = false
  public private(set) var isDone = false
  public private(set) var isUnsupported = false
  public private(set) var errorMessage: String?

  private var pending: [ReportStep] = []
  private var didLeave = false
  private let confirmation: ReportConfirmation
  private let keep: @MainActor ([ReportStepKind]) async -> Void
  private let steps: [ReportStep]
  private let send: @MainActor (String) async -> ReportOutcome

  public init(
    title: String, steps: [ReportStep] = [], choices: [ReportChoice] = [],
    resuming: [ReportStepKind] = [], leaveNotes: [String] = [],
    confirmation: ReportConfirmation = .shared,
    keep: @escaping @MainActor ([ReportStepKind]) async -> Void = { _ in },
    send: @escaping @MainActor (String) async -> ReportOutcome
  ) {
    self.title = title
    self.steps = steps
    self.choices = choices
    self.leaveNotes = leaveNotes
    self.send = send
    self.confirmation = confirmation
    self.keep = keep
    if !resuming.isEmpty { resume(resuming) }
  }

  private func resume(_ kinds: [ReportStepKind]) {
    let all = steps + choices.map(\.step)
    pending = kinds.compactMap { kind in all.first { $0.kind == kind } }
    for index in choices.indices {
      choices[index].isOn = kinds.contains(choices[index].step.kind)
    }
    isSent = true
    isDone = pending.isEmpty
    errorMessage = pending.first.map { Self.failure($0.kind) }
  }

  public var leftChat: Bool { didLeave }

  public var shownLeaveNotes: [String] {
    let willLeave =
      isSent
      ? pending.first?.kind == .leave
      : choices.contains { $0.isOn && $0.step.kind == .leave }
    return willLeave ? leaveNotes : []
  }

  public var giveUpTitle: String? {
    guard isSent, !isDone else { return nil }
    switch pending.first?.kind {
    case .leave: return localized("Stay in this chat")
    case .decline: return localized("Keep the invitation")
    case .block: return localized("Don’t block")
    case nil: return nil
    }
  }

  public func giveUp() async {
    guard !isWorking else { return }
    pending = []
    await keep([])
  }

  public var actionTitle: String {
    guard isSent else {
      if choices.contains(where: { $0.isOn && $0.step.kind == .leave }) {
        return localized("Report and leave")
      }
      if steps.contains(where: { $0.kind == .decline }) {
        if choices.contains(where: { $0.isOn && $0.step.kind == .block }) {
          return localized("Report, decline and block")
        }
        return localized("Report and decline")
      }
      return localized("Report")
    }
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
        await keep(pending.map(\.kind))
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
      if step.kind == .leave { didLeave = true }
      pending.removeFirst()
      await keep(pending.map(\.kind))
    }
    isDone = true
    if didLeave { confirmation.post() }
  }

  private static func failure(_ kind: ReportStepKind) -> String {
    switch kind {
    case .leave: localized("The report was sent, but you could not leave the chat.")
    case .decline: localized("The report was sent, but the invitation could not be declined.")
    case .block:
      localized(
        "The report was sent, but the person could not be blocked. You can also block them from their profile in a chat you share."
      )
    }
  }
}
