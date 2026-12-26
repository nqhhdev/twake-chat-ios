import Domain
import Foundation
import OSLog

/// The rows the room screen draws, built from the timeline items as Telegram and iMessage group them: consecutive
/// messages of one sender within `groupInterval` form a group (the name on the first bubble, the avatar and the tail on
/// the last, tighter spacing inside), and the pictures one person sent together form an album, with the rules of
/// Twake web (`groupAlbums`) but stricter: one sender, the same batch key (`TimelineMessage.batchId`; pictures without a
/// key were not sent together and stay single messages), each within
/// `albumInterval` of the previous one, the caption only on the last and a reply only on the first.
public enum ChatRow: Identifiable, Equatable {
  case message(MessageRowModel)
  case album(AlbumRowModel)
  case other(TimelineItem)
  /// Room events in a row ("joined", "changed the avatar"…), folded into one line the user can open.
  case notices(NoticesRowModel)

  public var id: String {
    switch self {
    case .message(let row): row.id
    case .album(let row): row.id
    case .other(let item): item.id
    case .notices(let row): row.id
    }
  }
}

extension ChatRow {
  /// How many messages from other people sit below the row `id`: what arrived since the user scrolled up from it,
  /// shown on the scroll-down button as Flutter and the web do. `0` when the row is no longer in the list.
  public static func incomingCount(after id: String?, in rows: [ChatRow]) -> Int {
    guard let id, let index = rows.firstIndex(where: { $0.id == id }) else { return 0 }
    return rows[(index + 1)...].reduce(0) { count, row in
      switch row {
      case .message(let row): count + (row.message.isOwn ? 0 : 1)
      case .album(let row): count + (row.messages.first?.isOwn == false ? row.messages.count : 0)
      case .other, .notices: count
      }
    }
  }
}

/// Consecutive room events shown as one foldable line.
public struct NoticesRowModel: Equatable, Identifiable {
  /// The newest event's item id, so prepending older notices keeps this row's identity.
  public let id: String
  public let texts: [String]
}

/// Where a bubble sits in its sender's group.
public struct GroupPosition: Equatable, Sendable {
  public let isFirst: Bool
  public let isLast: Bool

  public init(isFirst: Bool, isLast: Bool) {
    self.isFirst = isFirst
    self.isLast = isLast
  }

  public static let alone = GroupPosition(isFirst: true, isLast: true)
}

public struct MessageRowModel: Equatable, Identifiable {
  public let id: String
  public let message: TimelineMessage
  public let position: GroupPosition
  /// Someone else has read up to this message or past it; the user's own messages show a double tick.
  public var isRead = false
}

public struct AlbumRowModel: Equatable, Identifiable {
  /// The album's batch id, or the first picture's item id when there is no batch.
  public let id: String
  public let messages: [TimelineMessage]
  public let position: GroupPosition
  /// Someone else has read up to this album or past it.
  public var isRead = false

  /// The caption of the album: the last caption one of its pictures has.
  public var caption: String? {
    captionMessage?.body.mediaCaption
  }

  var captionMessage: TimelineMessage? {
    messages.last { message in
      if case .image = message.body { message.body.mediaCaption != nil } else { false }
    }
  }
}

public enum TimelineRows {
  /// Messages of one sender closer than this stay in one group.
  public static let groupInterval: TimeInterval = 5 * 60
  /// Pictures further apart than this do not join.
  public static let albumInterval: TimeInterval = 60
  /// The most pictures one album holds; more start a new album.
  public static let albumLimit = 10

  private static let signposter = OSSignposter(
    subsystem: "app.twake.ios.chat", category: "Performance")

  struct Snapshot: Equatable {
    var items: [TimelineItem]
    var rows: [ChatRow]
    var itemCounts: [Int]
    var gifsOff: Bool
    var preservedRowCount: Int
    var rebuiltItemCount: Int

    mutating func follow(gifsOff: Bool) -> Bool {
      let holdsGif = items.contains {
        if case .message(let message) = $0.kind { RoomViewModel.isGif(message) } else { false }
      }
      guard !holdsGif else { return false }
      self.gifsOff = gifsOff
      return true
    }
  }

  public static func rows(from items: [TimelineItem], gifsOff: Bool = false) -> [ChatRow] {
    built(from: items, gifsOff: gifsOff).rows
  }

  static func publish(
    _ items: [TimelineItem], gifsOff: Bool = false, reusing previous: Snapshot? = nil
  ) -> Snapshot {
    guard let previous, previous.gifsOff == gifsOff, countsMatch(previous) else {
      return fresh(items, gifsOff: gifsOff)
    }
    if previous.items == items {
      var same = previous
      same.preservedRowCount = previous.rows.count
      same.rebuiltItemCount = 0
      return same
    }
    let start = reusablePrefix(previous: previous.items, next: items, gifsOff: gifsOff)
    guard start > 0 else { return fresh(items, gifsOff: gifsOff) }
    var covered = 0
    var keep = 0
    for count in previous.itemCounts {
      if covered + count > start { break }
      covered += count
      keep += 1
    }
    guard covered == start else { return fresh(items, gifsOff: gifsOff) }
    let suffix = built(
      from: Array(items[start...]), gifsOff: gifsOff,
      leadingContinues: continuesPrevious(start: start, in: items, gifsOff: gifsOff))
    return Snapshot(
      items: items,
      rows: Array(previous.rows.prefix(keep)) + suffix.rows,
      itemCounts: Array(previous.itemCounts.prefix(keep)) + suffix.itemCounts,
      gifsOff: gifsOff,
      preservedRowCount: keep,
      rebuiltItemCount: items.count - start)
  }

  /// Runs of at least this many room events fold into one line.
  public static let noticeFoldMinimum = 3

  private struct Built {
    var rows: [ChatRow]
    var itemCounts: [Int]
  }

  private static func fresh(_ items: [TimelineItem], gifsOff: Bool) -> Snapshot {
    let built = built(from: items, gifsOff: gifsOff)
    return Snapshot(
      items: items, rows: built.rows, itemCounts: built.itemCounts, gifsOff: gifsOff,
      preservedRowCount: 0, rebuiltItemCount: items.count)
  }

  private static func countsMatch(_ snapshot: Snapshot) -> Bool {
    snapshot.itemCounts.count == snapshot.rows.count
      && snapshot.itemCounts.reduce(0, +) == snapshot.items.count
  }

  private static func built(
    from items: [TimelineItem], gifsOff: Bool, leadingContinues: Bool = false
  ) -> Built {
    let interval = signposter.beginInterval("RowsBuild")
    defer { signposter.endInterval("RowsBuild", interval) }
    // 1. Albums: runs of at least two pictures sent together.
    var units: [Unit] = []
    var unitCounts: [Int] = []
    for item in items {
      guard case .message(let message) = item.kind else {
        units.append(.other(item))
        unitCounts.append(1)
        continue
      }
      let isPicture =
        isAlbumPicture(message) && !RoomViewModel.isHiddenGif(message, gifsOff: gifsOff)
      if isPicture, case .pictures(let id, var run)? = units.last,
        let previous = run.last, canJoin(message, after: previous, runCount: run.count)
      {
        run.append(message)
        units[units.count - 1] = .pictures(id: id, run)
        unitCounts[unitCounts.count - 1] += 1
      } else if isPicture {
        // batchId stays the same when an older picture of the same send is prepended, so the row id does not change.
        units.append(.pictures(id: message.batchId ?? item.id, [message]))
        unitCounts.append(1)
      } else {
        units.append(.message(id: item.id, message))
        unitCounts.append(1)
      }
    }
    // 2. Read: someone else read a unit when a receipt of theirs sits on it or on a later message, or when they
    // wrote a later message.
    var isRead = Array(repeating: false, count: units.count)
    var readLater = false
    for (index, unit) in units.enumerated().reversed() {
      readLater = readLater || unit.messages.contains { $0.readCount > 0 || !$0.isOwn }
      isRead[index] = readLater
    }
    // 3. Groups: a unit continues the previous one when the same sender sent it soon after.
    var rows: [ChatRow] = []
    var counts: [Int] = []
    for (index, unit) in units.enumerated() {
      let previous = index > 0 ? units[index - 1] : nil
      let next = index + 1 < units.count ? units[index + 1] : nil
      let follows = index == 0 ? leadingContinues : continues(unit, after: previous)
      let position = GroupPosition(
        isFirst: !follows, isLast: !continues(next, after: unit))
      counts.append(unitCounts[index])
      switch unit {
      case .other(let item):
        rows.append(.other(item))
      case .message(let id, let message):
        rows.append(
          .message(
            MessageRowModel(id: id, message: message, position: position, isRead: isRead[index])))
      case .pictures(let id, let run) where run.count == 1:
        rows.append(
          .message(
            MessageRowModel(id: id, message: run[0], position: position, isRead: isRead[index])))
      case .pictures(let id, let run):
        rows.append(
          .album(AlbumRowModel(id: id, messages: run, position: position, isRead: isRead[index])))
      }
    }
    return foldingNotices(in: rows, counts: counts)
  }

  /// Folds each run of `noticeFoldMinimum` or more consecutive room events into one `.notices` row.
  private static let simultaneousRingInterval: TimeInterval = 10

  private static func isSameCall(_ first: ChatRow?, _ second: ChatRow) -> Bool {
    guard case .other(let first) = first, case .call(let earlier) = first.kind,
      case .other(let second) = second, case .call(let later) = second.kind
    else { return false }
    return later.date.timeIntervalSince(earlier.date) <= simultaneousRingInterval
  }

  private static func merged(_ earlier: ChatRow, into later: ChatRow) -> ChatRow {
    guard case .other(let first) = earlier, case .call(let dropped) = first.kind,
      case .other(let item) = later, case .call(let kept) = item.kind
    else { return later }
    return .other(
      TimelineItem(
        id: item.id, kind: .call(kept.keepingDecline(of: dropped)), visibility: item.visibility,
        eventId: item.eventId))
  }

  private static func isCall(_ item: TimelineItem) -> Bool {
    if case .call = item.kind { return true }
    return false
  }

  private static func foldingNotices(in rows: [ChatRow], counts: [Int]) -> Built {
    var result: [ChatRow] = []
    var resultCounts: [Int] = []
    var run: [TimelineItem] = []
    var runCounts: [Int] = []
    func flush() {
      if run.count >= noticeFoldMinimum {
        let texts = run.compactMap { item -> String? in
          if case .stateNotice(let text) = item.kind { text } else { nil }
        }
        // The newest event's id, so prepending an older notice does not change the row.
        result.append(.notices(NoticesRowModel(id: run[run.count - 1].id, texts: texts)))
        resultCounts.append(runCounts.reduce(0, +))
      } else {
        result.append(contentsOf: run.map(ChatRow.other))
        resultCounts.append(contentsOf: runCounts)
      }
      run = []
      runCounts = []
    }
    for (row, count) in zip(rows, counts) {
      if case .other(let item) = row, case .stateNotice = item.kind {
        run.append(item)
        runCounts.append(count)
      } else {
        flush()
        if isSameCall(result.last, row) {
          result[result.count - 1] = merged(result[result.count - 1], into: row)
          resultCounts[resultCounts.count - 1] += count
        } else {
          result.append(row)
          resultCounts.append(count)
        }
      }
    }
    flush()
    return Built(rows: result, itemCounts: resultCounts)
  }

  private enum Unit {
    case message(id: String, TimelineMessage)
    case pictures(id: String, [TimelineMessage])
    case other(TimelineItem)

    var messages: [TimelineMessage] {
      switch self {
      case .message(_, let message): [message]
      case .pictures(_, let run): run
      case .other: []
      }
    }

    var first: TimelineMessage? {
      switch self {
      case .message(_, let message): message
      case .pictures(_, let run): run.first
      case .other: nil
      }
    }

    var last: TimelineMessage? {
      switch self {
      case .message(_, let message): message
      case .pictures(_, let run): run.last
      case .other: nil
      }
    }
  }

  private static func continues(_ unit: Unit?, after previous: Unit?) -> Bool {
    guard let current = unit?.first, let before = previous?.last else { return false }
    return current.senderId == before.senderId
      && current.date.timeIntervalSince(before.date) < groupInterval
  }

  /// Whether `message` continues the album of `runCount` pictures that `previous` ends, as Twake web joins them:
  /// `previous` has no caption (a send puts it on its last picture) and is a reply only as the first picture,
  /// `message` is no reply, both carry the same batch key, one sender, close in time. Two pictures without a key are
  /// not joined: only a key says they were picked and sent together. Day dividers and the
  /// read marker sit between the pictures as other rows, so they end the album as web's day and unread breaks do.
  private static func canJoin(
    _ message: TimelineMessage, after previous: TimelineMessage, runCount: Int
  ) -> Bool {
    runCount < albumLimit && !hasCaption(previous) && (previous.reply == nil || runCount == 1)
      && message.reply == nil && message.batchId != nil && message.batchId == previous.batchId
      && message.senderId == previous.senderId
      && message.date.timeIntervalSince(previous.date) <= albumInterval
  }

  private static func hasCaption(_ message: TimelineMessage) -> Bool {
    guard case .image(let caption) = message.body else { return false }
    return caption?.isEmpty == false
  }

  /// A picture that can sit in an album, as on web: sent (one still sending shows alone), with its media, and in the
  /// room's main timeline.
  private static func isAlbumPicture(_ message: TimelineMessage) -> Bool {
    guard case .image = message.body, message.media != nil, message.sendState == .sent,
      message.threadRootId == nil
    else { return false }
    return true
  }

  private static func reusablePrefix(
    previous: [TimelineItem], next: [TimelineItem], gifsOff: Bool
  ) -> Int {
    let diverge = firstDifference(previous, next)
    guard diverge > 0 else { return 0 }
    var start = diverge
    for _ in 0..<8 {
      let nextStart = expandStructure(
        start: start, diverge: diverge, previous: previous, next: next, gifsOff: gifsOff)
      if nextStart == start { return start }
      start = nextStart
    }
    return start
  }

  private static func expandStructure(
    start: Int, diverge: Int, previous: [TimelineItem], next: [TimelineItem], gifsOff: Bool
  ) -> Int {
    var index = min(start, next.count)
    index = expandAlbum(index, in: next, gifsOff: gifsOff)
    index = expandNotices(index, diverge: diverge, previous: previous, next: next)
    while index > 0, index < next.count, isCall(next[index]), isCall(next[index - 1]) {
      index -= 1
    }
    index = expandAlbum(index, in: next, gifsOff: gifsOff)
    index = expandGroup(index, previous: previous, next: next, gifsOff: gifsOff)
    index = expandRead(index, previous: previous, next: next, gifsOff: gifsOff)
    return index
  }

  private static func firstDifference(_ previous: [TimelineItem], _ next: [TimelineItem]) -> Int {
    let limit = min(previous.count, next.count)
    for index in 0..<limit where previous[index] != next[index] { return index }
    return limit
  }

  private static func expandAlbum(_ start: Int, in items: [TimelineItem], gifsOff: Bool) -> Int {
    guard start > 0, start < items.count else { return start }
    return albumUnitStart(at: start, in: items, gifsOff: gifsOff)
  }

  private static func expandNotices(
    _ start: Int, diverge: Int, previous: [TimelineItem], next: [TimelineItem]
  ) -> Int {
    guard start > 0 else { return start }
    let beginsWithNotice = start < next.count && isNotice(next[start])
    let replacedNotice = diverge < previous.count && isNotice(previous[diverge]) && start <= diverge
    guard beginsWithNotice || replacedNotice else { return start }
    var index = min(start, next.count)
    while index > 0, isNotice(next[index - 1]) { index -= 1 }
    if replacedNotice {
      var old = min(start, diverge)
      while old > 0 {
        let before = old - 1
        let wasNotice = before < previous.count && isNotice(previous[before])
        let stillNotice = before < next.count && isNotice(next[before])
        if !wasNotice && !stillNotice { break }
        old -= 1
      }
      index = min(index, old)
    }
    return index
  }

  private static func expandGroup(
    _ start: Int, previous: [TimelineItem], next: [TimelineItem], gifsOff: Bool
  ) -> Int {
    guard start > 0 else { return 0 }
    if start < next.count {
      let snapped = albumUnitStart(at: start, in: next, gifsOff: gifsOff)
      if snapped < start { return snapped }
    }
    guard groupTailChanges(start: start, previous: previous, next: next, gifsOff: gifsOff) else {
      return start
    }
    let source = start <= next.count ? next : previous
    return albumUnitStart(at: start - 1, in: source, gifsOff: gifsOff)
  }

  private static func groupTailChanges(
    start: Int, previous: [TimelineItem], next: [TimelineItem], gifsOff: Bool
  ) -> Bool {
    continuesPrevious(start: start, in: next, gifsOff: gifsOff)
      != continuesPrevious(start: start, in: previous, gifsOff: gifsOff)
  }

  private static func continuesPrevious(
    start: Int, in items: [TimelineItem], gifsOff: Bool
  ) -> Bool {
    guard start > 0, start < items.count else { return false }
    guard albumUnitStart(at: start, in: items, gifsOff: gifsOff) == start else { return true }
    let end = unitEnd(from: start, in: items, gifsOff: gifsOff)
    let previousStart = albumUnitStart(at: start - 1, in: items, gifsOff: gifsOff)
    return continuesGroup(start..<end, after: previousStart..<start, in: items)
  }

  private static func expandRead(
    _ start: Int, previous: [TimelineItem], next: [TimelineItem], gifsOff: Bool
  ) -> Int {
    guard hasReadSignal(previous, from: start) != hasReadSignal(next, from: start) else {
      return start
    }
    var index = min(start, next.count)
    while index > 0 {
      let unitStart = albumUnitStart(at: index - 1, in: next, gifsOff: gifsOff)
      if next[unitStart..<index].contains(where: isReadSignal) { return index }
      if unitStart == 0 { return 0 }
      index = unitStart
    }
    return 0
  }

  private static func hasReadSignal(_ items: [TimelineItem], from index: Int) -> Bool {
    guard index < items.count else { return false }
    return items[index...].contains(where: isReadSignal)
  }

  private static func isReadSignal(_ item: TimelineItem) -> Bool {
    guard case .message(let message) = item.kind else { return false }
    return message.readCount > 0 || !message.isOwn
  }

  private static func isNotice(_ item: TimelineItem) -> Bool {
    if case .stateNotice = item.kind { return true }
    return false
  }

  private static func albumUnitStart(at index: Int, in items: [TimelineItem], gifsOff: Bool) -> Int
  {
    guard items.indices.contains(index), albumPicture(items[index], gifsOff: gifsOff) != nil else {
      return items.indices.contains(index) ? index : min(max(index, 0), items.count)
    }
    var runStart = index
    while runStart > 0, joinsAlbum(items[runStart], after: items[runStart - 1], gifsOff: gifsOff) {
      runStart -= 1
    }
    let offset = index - runStart
    return runStart + (offset / albumLimit) * albumLimit
  }

  private static func unitEnd(from start: Int, in items: [TimelineItem], gifsOff: Bool) -> Int {
    guard start < items.count else { return min(max(start, 0), items.count) }
    guard albumPicture(items[start], gifsOff: gifsOff) != nil else { return start + 1 }
    var end = start + 1
    var count = 1
    while end < items.count, count < albumLimit,
      let previous = albumPicture(items[end - 1], gifsOff: gifsOff),
      let current = albumPicture(items[end], gifsOff: gifsOff),
      canJoin(current, after: previous, runCount: count)
    {
      end += 1
      count += 1
    }
    return end
  }

  private static func joinsAlbum(
    _ item: TimelineItem, after previous: TimelineItem, gifsOff: Bool
  ) -> Bool {
    guard let message = albumPicture(item, gifsOff: gifsOff),
      let before = albumPicture(previous, gifsOff: gifsOff), message.reply == nil
    else { return false }
    return canJoin(message, after: before, runCount: before.reply == nil ? 2 : 1)
  }

  private static func albumPicture(_ item: TimelineItem, gifsOff: Bool) -> TimelineMessage? {
    guard case .message(let message) = item.kind, isAlbumPicture(message),
      !RoomViewModel.isHiddenGif(message, gifsOff: gifsOff)
    else { return nil }
    return message
  }

  private static func continuesGroup(
    _ next: Range<Int>, after previous: Range<Int>, in items: [TimelineItem]
  ) -> Bool {
    guard let current = message(in: items, at: next.lowerBound),
      let before = message(in: items, at: previous.upperBound - 1)
    else { return false }
    return current.senderId == before.senderId
      && current.date.timeIntervalSince(before.date) < groupInterval
  }

  private static func message(in items: [TimelineItem], at index: Int) -> TimelineMessage? {
    guard items.indices.contains(index), case .message(let message) = items[index].kind else {
      return nil
    }
    return message
  }
}

extension ChatRow {
  /// The message picked when this row is tapped in selection mode: a sent message, or the last picture of an album.
  var selectableMessage: TimelineMessage? {
    switch self {
    case .message(let model): model.message.eventId == nil ? nil : model.message
    case .album(let model): model.messages.last
    case .other, .notices: nil
    }
  }
}
