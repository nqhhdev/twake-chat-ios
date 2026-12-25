import Domain
import OSLog

struct TimelineList {
  struct Update {
    let items: [Domain.TimelineItem]?
    let changed: [Domain.TimelineItem]
  }

  private static let replaceLimit = 8
  private static let signposter = OSSignposter(
    subsystem: "app.twake.ios.chat", category: "Performance")

  private var mapped: [Domain.TimelineItem?] = []
  private var published: [Domain.TimelineItem] = []

  mutating func apply(_ batch: [ListDiff<Domain.TimelineItem?>]) -> Update {
    let interval = Self.signposter.beginInterval("TimelineApply")
    defer { Self.signposter.endInterval("TimelineApply", interval) }
    var isDirty = false
    var replaced: [Int] = []
    var isShifted = false
    var changed: [Domain.TimelineItem] = []
    for diff in batch {
      switch diff {
      case .append(let values):
        changed += values.compactMap { $0 }
        isDirty = isDirty || values.contains { $0 != nil }
      case .reset(let values):
        changed += values.compactMap { $0 }
        isDirty = true
      case .clear:
        isDirty = isDirty || !mapped.isEmpty
      case .pushFront(let value), .pushBack(let value):
        if let value { changed.append(value) }
        isDirty = isDirty || value != nil
      case .insert(let index, let value):
        guard index >= 0, index <= mapped.count else { break }
        if let value { changed.append(value) }
        isDirty = isDirty || value != nil
      case .set(let index, let value):
        guard mapped.indices.contains(index), mapped[index] != value else { break }
        if let value { changed.append(value) }
        if value != nil, mapped[index] != nil {
          replaced.append(index)
        } else {
          isDirty = true
        }
      case .popFront:
        isDirty = isDirty || mapped.first.flatMap { $0 } != nil
      case .popBack:
        isDirty = isDirty || mapped.last.flatMap { $0 } != nil
      case .remove(let index):
        isDirty = isDirty || (mapped.indices.contains(index) && mapped[index] != nil)
      case .truncate(let length):
        isDirty = isDirty || (length >= 0 && mapped.dropFirst(length).contains { $0 != nil })
      }
      if case .set = diff {} else { isShifted = true }
      diff.apply(to: &mapped)
    }
    let isStale = isShifted && !replaced.isEmpty
    let isPublishing =
      isDirty || isStale || replaced.count > Self.replaceLimit ? rebuild() : replace(at: replaced)
    return Update(items: isPublishing ? published : nil, changed: Self.latest(changed))
  }

  private mutating func rebuild() -> Bool {
    let visible = mapped.compactMap { $0 }
    guard visible != published else { return false }
    published = visible
    return true
  }

  private mutating func replace(at indices: [Int]) -> Bool {
    var isChanged = false
    for index in indices {
      var position = 0
      for earlier in mapped.indices.prefix(index) where mapped[earlier] != nil { position += 1 }
      guard let item = mapped[index], published[position] != item else { continue }
      published[position] = item
      isChanged = true
    }
    return isChanged
  }

  private static func latest(_ items: [Domain.TimelineItem]) -> [Domain.TimelineItem] {
    guard items.count > 1 else { return items }
    var seen: Set<String> = []
    return items.reversed().filter { seen.insert($0.id).inserted }.reversed()
  }
}
