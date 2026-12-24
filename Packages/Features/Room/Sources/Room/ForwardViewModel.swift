import Domain
import Foundation
import Observation

@MainActor @Observable
final class ForwardViewModel {
  static let limit = 10

  enum Phase: Equatable {
    case picking
    case sending
    case finished
  }

  struct Report: Equatable {
    var failed = 0
    var error: TimelineError?
    var deleted = 0
    var unreadable = 0
    var refusedGifs = 0
    var gifRefusal: RoomViewModel.GifForwardRefusal?

    var isComplete: Bool {
      failed == 0 && deleted == 0 && unreadable == 0 && refusedGifs == 0
    }
    var canRetry: Bool { failed > 0 || gifRefusal == .unknown }
  }

  enum Outcome: Equatable {
    case waiting
    case sending
    case done(Report)
  }

  let messages: [TimelineMessage]
  private(set) var selected: [RoomSummary] = []
  private(set) var phase = Phase.picking
  private(set) var outcomes: [String: Outcome] = [:]
  @ObservationIgnored private var delivered: [String: Set<Int>] = [:]
  @ObservationIgnored private let room: RoomViewModel

  init(messages: [TimelineMessage], room: RoomViewModel) {
    self.messages = messages
    self.room = room
  }

  var targets: [RoomSummary] {
    room.forwardTargets().filter { !$0.isSpace && !$0.isInvite && !$0.isArchived }
  }

  var isFull: Bool { selected.count >= Self.limit }

  func isSelected(_ target: RoomSummary) -> Bool {
    selected.contains { $0.id == target.id }
  }

  func toggle(_ target: RoomSummary) {
    guard phase == .picking else { return }
    if isSelected(target) {
      selected.removeAll { $0.id == target.id }
    } else if !isFull {
      selected.append(target)
    }
  }

  var isComplete: Bool {
    phase == .finished
      && selected.allSatisfy { report(of: $0).map(\.isComplete) == true }
  }

  var canRetry: Bool {
    phase == .finished && selected.contains { report(of: $0)?.canRetry == true }
  }

  func report(of target: RoomSummary) -> Report? {
    if case .done(let report) = outcomes[target.id] { report } else { nil }
  }

  func send() async {
    guard phase != .sending else { return }
    let pending =
      phase == .picking ? selected : selected.filter { report(of: $0)?.canRetry == true }
    guard !pending.isEmpty else { return }
    phase = .sending
    room.beginSend()
    defer { room.endSend() }
    room.errorMessage = nil
    room.endSelecting()
    for target in pending { outcomes[target.id] = .waiting }
    let contents = await contents()
    for target in pending {
      outcomes[target.id] = .sending
      outcomes[target.id] = .done(await deliver(contents, to: target))
    }
    phase = .finished
    conclude()
  }

  private enum Prepared {
    case ready(ForwardContent)
    case deleted
    case unreadable
    case failed(TimelineError)
  }

  private func contents() async -> [Prepared] {
    var contents: [Prepared] = []
    for message in messages {
      guard let eventId = message.eventId, message.body != .redacted,
        !room.isDeleted(eventId: eventId)
      else {
        contents.append(.deleted)
        continue
      }
      if case .unableToDecrypt = message.body {
        contents.append(.unreadable)
        continue
      }
      do {
        contents.append(.ready(try await room.repository.forwardContent(eventId: eventId)))
      } catch {
        contents.append(.failed(error))
      }
    }
    return contents
  }

  private func deliver(_ contents: [Prepared], to target: RoomSummary) async -> Report {
    let refusal = await room.withoutRefusedGifs(messages, to: target).refusal
    var report = Report()
    for (index, message) in messages.enumerated()
    where delivered[target.id]?.contains(index) != true {
      if let refusal, RoomViewModel.isGif(message) {
        report.refusedGifs += 1
        report.gifRefusal = refusal
        continue
      }
      switch contents[index] {
      case .deleted:
        report.deleted += 1
      case .unreadable:
        report.unreadable += 1
      case .failed(let error):
        report.failed += 1
        report.error = error
      case .ready(let content):
        guard report.failed == 0 else {
          report.failed += 1
          continue
        }
        do {
          try await room.repository.forward(content, to: target.id)
          delivered[target.id, default: []].insert(index)
        } catch {
          report.failed += 1
          report.error = error
        }
      }
    }
    return report
  }

  private func conclude() {
    let incomplete = selected.filter { report(of: $0)?.isComplete != true }
    if incomplete.isEmpty {
      if selected.count == 1, let target = selected.first {
        room.showToast(localized("Forwarded to \(target.name)"))
      } else {
        room.showToast(localized("Forwarded to \(selected.count) chats"))
      }
    } else {
      let names = incomplete.map(\.name).formatted(.list(type: .and))
      room.errorMessage = localized("Not everything was forwarded to \(names).")
    }
  }

  func summary(of target: RoomSummary) -> String {
    switch outcomes[target.id] {
    case nil: ""
    case .waiting?: localized("Waiting")
    case .sending?: localized("Sending")
    case .done(let report)?:
      report.isComplete ? localized("Sent") : explanation(report, target: target)
    }
  }

  private func explanation(_ report: Report, target: RoomSummary) -> String {
    var parts: [String] = []
    if report.failed > 0 {
      parts.append(localized("\(report.failed) messages could not be forwarded."))
      switch report.error {
      case .notEncrypted: parts.append(RoomViewModel.notEncryptedRefusal)
      case .forbidden: parts.append(localized("You are not allowed to post in this chat."))
      case .network:
        parts.append(localized("Could not reach the server. Check your connection and try again."))
      default: break
      }
    }
    if report.deleted > 0 {
      parts.append(localized("\(report.deleted) deleted messages were not forwarded."))
    }
    if report.unreadable > 0 {
      parts.append(
        localized("\(report.unreadable) messages could not be decrypted and were not forwarded."))
    }
    if let refusal = report.gifRefusal {
      parts.append(
        RoomViewModel.gifsForwardRefusal(refusal, count: report.refusedGifs, room: target))
    }
    return parts.joined(separator: " ")
  }
}

extension RoomViewModel {
  nonisolated static func canForward(_ message: TimelineMessage) -> Bool {
    guard message.eventId != nil else { return false }
    return switch message.body {
    case .redacted, .unableToDecrypt: false
    default: true
    }
  }

  func isDeleted(eventId: String) -> Bool {
    guard case .loaded(let items) = state else { return false }
    return items.contains { item in
      guard case .message(let message) = item.kind else { return false }
      return message.eventId == eventId && message.body == .redacted
    }
  }
}
