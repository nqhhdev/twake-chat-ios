import Domain
import EventKit
import EventKitUI
import SwiftUI

protocol CalendarEventFields: AnyObject {
  var title: String! { get set }
  var isAllDay: Bool { get set }
  var timeZone: TimeZone? { get set }
  var startDate: Date! { get set }
  var endDate: Date! { get set }
  var url: URL? { get set }
  var location: String? { get set }
  var notes: String? { get set }
}

extension EKEvent: CalendarEventFields {}

struct CalendarEventEditor: UIViewControllerRepresentable {
  let draft: CalendarEventDraft
  @Environment(\.dismiss) private var dismiss

  static func event(_ draft: CalendarEventDraft, in store: EKEventStore) -> EKEvent {
    let event = EKEvent(eventStore: store)
    fill(event, with: draft)
    return event
  }

  static func fill(_ event: some CalendarEventFields, with draft: CalendarEventDraft) {
    event.title = draft.title
    event.isAllDay = draft.isAllDay
    event.timeZone = draft.timeZone
    event.startDate = draft.start
    event.endDate = draft.end
    event.url = draft.link
    event.location = draft.location
    event.notes = draft.notes
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> EKEventEditViewController {
    let controller = EKEventEditViewController()
    let store = context.coordinator.store
    controller.eventStore = store
    controller.event = Self.event(draft, in: store)
    controller.editViewDelegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ controller: EKEventEditViewController, context: Context) {
    context.coordinator.close = { dismiss() }
  }

  final class Coordinator: NSObject, EKEventEditViewDelegate {
    let store = EKEventStore()
    var close: () -> Void = {}

    func eventEditViewController(
      _ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction
    ) {
      close()
    }
  }
}

extension View {
  func calendarEventEditor(_ draft: Binding<CalendarEventDraft?>) -> some View {
    sheet(item: draft) { CalendarEventEditor(draft: $0).ignoresSafeArea() }
  }
}
