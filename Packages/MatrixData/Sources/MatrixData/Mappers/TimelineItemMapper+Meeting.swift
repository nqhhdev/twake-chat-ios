import Domain
import MatrixRustSDK

extension TimelineItemMapper {
  static func meeting(
    _ body: TimelineMessage.Body, isEdited: Bool, _ event: EventTimelineItem, _ marks: EventMarks
  ) -> MeetingCard? {
    guard case .text(let text) = body, isEdited || text.contains("📅") || text.contains("://")
    else { return nil }
    return marks.meeting(of: event, isEdited: isEdited)
  }
}
