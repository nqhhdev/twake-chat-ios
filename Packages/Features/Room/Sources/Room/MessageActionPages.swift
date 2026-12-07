import Foundation

struct MessageActionContext: Equatable, Sendable {
  var isSent = false
  var isOwn = false
  var isText = false
  var hasText = false
  var hasSelectableText = false
  var hasMedia = false
  var canSaveToPhotos = false
  var canOpenThreads = false
  var canSave = false
  var isSaved = false
  var isPinned = false
  var canTranscribe = false
  var isTranscribed = false
  var canTranslate = false
  var isTranslated = false
  var isEdited = false
  var canEndPoll = false
  var canDelete = false
}

enum MessageActionKind: String, Equatable, Sendable {
  case reply
  case forward
  case copy
  case info
  case save
  case unsave
  case pin
  case unpin
  case translate
  case showOriginal
  case edit
  case replyInThread
  case selectText
  case select
  case copyLink
  case seenBy
  case editHistory
  case transcribe
  case hideTranscription
  case share
  case saveToPhotos
  case endPoll
  case report
  case block
  case delete
  case more

  var isDestructive: Bool {
    self == .delete || self == .block
  }

  var keepsLayerOpen: Bool { self == .selectText }
}

enum MessageActionPages {
  static let regularPerPage = 5

  static func make(_ context: MessageActionContext) -> [[MessageActionKind]] {
    let regular = ordered(context)
    var chunks: [[MessageActionKind]] = []
    var start = 0
    while start < regular.count {
      let end = min(start + Self.regularPerPage, regular.count)
      chunks.append(Array(regular[start..<end]))
      start = end
    }
    if chunks.isEmpty { chunks = [context.canDelete ? [.delete] : []] }
    let showingMore = chunks.count > 1
    return chunks.map { page in
      var row = page
      if context.canDelete, row.last != .delete { row.append(.delete) }
      if showingMore { row.append(.more) }
      return row
    }
    .filter { !$0.isEmpty }
  }

  private static func ordered(_ context: MessageActionContext) -> [MessageActionKind] {
    var list: [MessageActionKind] = []
    if context.isSent {
      list.append(.reply)
      list.append(.forward)
    }
    if context.hasText { list.append(.copy) }
    if context.isSent { list.append(.info) }
    if context.isSent, context.canSave { list.append(context.isSaved ? .unsave : .save) }
    if context.isSent { list.append(context.isPinned ? .unpin : .pin) }
    if context.canTranslate {
      list.append(.translate)
    } else if context.isTranslated {
      list.append(.showOriginal)
    }
    if context.isSent, context.isOwn, context.isText { list.append(.edit) }
    if context.isSent, context.canOpenThreads { list.append(.replyInThread) }
    if context.hasSelectableText { list.append(.selectText) }
    if context.isSent { list.append(.select) }
    if context.isSent { list.append(.copyLink) }
    if context.isSent, context.isOwn { list.append(.seenBy) }
    if context.isSent, context.isEdited { list.append(.editHistory) }
    if context.canTranscribe {
      list.append(.transcribe)
    } else if context.isTranscribed {
      list.append(.hideTranscription)
    }
    if context.isSent, context.hasMedia { list.append(.share) }
    if context.canSaveToPhotos { list.append(.saveToPhotos) }
    if context.canEndPoll { list.append(.endPoll) }
    if context.isSent, !context.isOwn {
      list.append(.report)
      list.append(.block)
    }
    return list
  }
}
