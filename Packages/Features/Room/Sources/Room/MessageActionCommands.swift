import DesignSystem
import Domain
import UIKit

enum MessageActionRequest: Equatable {
  case forward([TimelineMessage])
  case report(TimelineMessage)
  case block(TimelineMessage)
  case selectText(TimelineMessage)
  case react(TimelineMessage)
  case delete(TimelineMessage)
}

extension RoomViewModel {
  func actionTitle(_ kind: MessageActionKind, of message: TimelineMessage) -> String {
    switch kind {
    case .sendFailure:
      message.explainedFailure.map { sendFailureReason($0, of: message) } ?? ""
    case .reply: localized("Reply")
    case .forward: localized("Forward")
    case .copy: localized("Copy")
    case .copyCaption: localized("Copy Caption")
    case .copyPicture: localized("Copy Picture")
    case .info: localized("Message Info")
    case .save: localized("Save")
    case .unsave: localized("Unsave")
    case .pin: localized("Pin")
    case .associateMeeting: localized("Associate with the room")
    case .addToCalendar: localized("Add to Calendar")
    case .unpin: localized("Unpin")
    case .translate: localized("Translate")
    case .showOriginal: localized("Show Original")
    case .edit: localized("Edit")
    case .addCaption: localized("Add Caption")
    case .editCaption: localized("Edit Caption")
    case .removeCaption: localized("Remove Caption")
    case .replyInThread: localized("Reply in Thread")
    case .selectText: localized("Select Text")
    case .select: localized("Select")
    case .copyLink: localized("Copy Link")
    case .seenBy: localized("Seen by")
    case .editHistory: localized("Edit History")
    case .transcribe: localized("Transcribe")
    case .hideTranscription: localized("Hide Transcription")
    case .share: localized("Share")
    case .saveToPhotos: localized("Save to Photos")
    case .endPoll: localized("End Poll")
    case .report: localized("Report")
    case .block: localized("Block")
    case .delete: localized("Delete")
    case .more: localized("More…")
    }
  }

  func perform(
    _ kind: MessageActionKind, on message: TimelineMessage, media: [TimelineMessage]
  ) -> MessageActionRequest? {
    switch kind {
    case .sendFailure: showSendFailure(message)
    case .reply: reply(to: message)
    case .forward: return .forward(Self.forwardable(media))
    case .copy: UIPasteboard.general.string = message.readableText
    case .copyPicture: startPictureCopy(media)
    case .info: infoMessage = message
    case .save, .unsave: Task { await toggleSaved(message) }
    case .pin, .unpin: Task { await togglePin(message) }
    case .associateMeeting: Task { await associateMeeting(message) }
    case .addToCalendar: addToCalendar(message)
    case .translate: translate(message)
    case .showOriginal: showOriginal(message)
    case .copyCaption: UIPasteboard.general.string = Self.caption(in: media)
    case .edit: edit(message)
    case .addCaption, .editCaption: editCaption(message)
    case .removeCaption: Task { await removeCaption(message) }
    case .replyInThread: openThread(on: message)
    case .selectText: return .selectText(message)
    case .select: startSelecting(message)
    case .copyLink: copyLink(to: message)
    case .seenBy: showReaders(of: message)
    case .editHistory: historyMessage = message
    case .transcribe: Task { await transcribe(message) }
    case .hideTranscription: hideTranscription(of: message)
    case .share: Task { await share(shareable(media)) }
    case .saveToPhotos: Task { await saveToPhotos(shareable(media)) }
    case .endPoll: Task { await endPoll(message) }
    case .report: return .report(message)
    case .block: return .block(message)
    case .delete: Task { await delete(message) }
    case .more: break
    }
    return nil
  }
}
