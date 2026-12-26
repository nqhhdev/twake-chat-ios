struct MessageActionContext: Equatable, Sendable {
  var isSent = false
  var isOwn = false
  var isEditable = false
  var hasFailure = false
  var hasText = false
  var hasCaption = false
  var canAddCaption = false
  var canEditCaption = false
  var canRemoveCaption = false
  var canCopyPicture = false
  var hasSelectableText = false
  var hasMedia = false
  var canSaveToPhotos = false
  var canCompose = false
  var canForward = false
  var canPin = false
  var canAssociateMeeting = false
  var hasMeeting = false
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

enum MessageActionKind: String, CaseIterable, Sendable {
  case sendFailure
  case reply
  case forward
  case copy
  case copyCaption
  case copyPicture
  case info
  case save
  case unsave
  case pin
  case unpin
  case associateMeeting
  case addToCalendar
  case translate
  case showOriginal
  case edit
  case addCaption
  case editCaption
  case removeCaption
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

  var isDestructive: Bool { self == .delete || self == .block }

  var keepsLayerOpen: Bool { self == .selectText || self == .more }
}

enum MessageActionPages {
  static let regularPerPage = 5

  static func make(_ context: MessageActionContext) -> [[MessageActionKind]] {
    let regular = ordered(context)
    var pages = stride(from: 0, to: regular.count, by: regularPerPage).map {
      Array(regular[$0..<min($0 + regularPerPage, regular.count)])
    }
    if pages.isEmpty, context.canDelete { pages = [[]] }
    let hasMore = pages.count > 1
    return pages.map { page in
      page + (context.canDelete ? [.delete] : []) + (hasMore ? [.more] : [])
    }
  }

  static func all(_ context: MessageActionContext) -> [MessageActionKind] {
    ordered(context) + (context.canDelete ? [.delete] : [])
  }

  private static func ordered(_ context: MessageActionContext) -> [MessageActionKind] {
    let sent = context.isSent
    let translation: MessageActionKind? =
      context.canTranslate ? .translate : context.isTranslated ? .showOriginal : nil
    let transcription: MessageActionKind? =
      context.canTranscribe ? .transcribe : context.isTranscribed ? .hideTranscription : nil
    let list: [MessageActionKind?] = [
      context.hasFailure ? .sendFailure : nil,
      sent && context.canCompose ? .reply : nil,
      sent && context.canForward ? .forward : nil,
      context.hasText ? .copy : nil,
      context.hasCaption ? .copyCaption : nil,
      context.canCopyPicture ? .copyPicture : nil,
      sent ? .info : nil,
      sent && context.canSave ? (context.isSaved ? .unsave : .save) : nil,
      sent && context.canPin ? (context.isPinned ? .unpin : .pin) : nil,
      sent && context.canAssociateMeeting ? .associateMeeting : nil,
      context.hasMeeting ? .addToCalendar : nil,
      translation,
      sent && context.isOwn && context.isEditable && context.canCompose ? .edit : nil,
      context.canAddCaption ? .addCaption : nil,
      context.canEditCaption ? .editCaption : nil,
      context.canRemoveCaption ? .removeCaption : nil,
      sent && context.canOpenThreads && context.canCompose ? .replyInThread : nil,
      context.hasSelectableText ? .selectText : nil,
      sent ? .select : nil,
      sent ? .copyLink : nil,
      sent && context.isOwn ? .seenBy : nil,
      sent && context.isEdited ? .editHistory : nil,
      transcription,
      sent && context.hasMedia ? .share : nil,
      sent && context.canSaveToPhotos ? .saveToPhotos : nil,
      context.canEndPoll ? .endPoll : nil,
      sent && !context.isOwn ? .report : nil,
      sent && !context.isOwn ? .block : nil,
    ]
    return list.compactMap(\.self)
  }
}

struct MessageActionPager: Equatable {
  private(set) var page = 0

  func shown(of count: Int) -> Int { max(0, min(page, count - 1)) }

  mutating func advance(count: Int) {
    guard count > 1 else { return }
    page = (shown(of: count) + 1) % count
  }

  mutating func back(count: Int) -> Bool {
    let current = shown(of: count)
    guard current > 0 else { return false }
    page = current - 1
    return true
  }
}
