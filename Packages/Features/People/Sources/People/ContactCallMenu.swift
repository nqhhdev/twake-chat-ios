import DesignSystem
import Domain
import SwiftUI

struct ContactCallMenu: ViewModifier {
  let person: Person
  let search: PeopleSearchViewModel
  let caller: PersonCaller?

  func body(content: Content) -> some View {
    if let caller, caller.canCall(person.id) {
      HStack(spacing: 8) {
        content
        Menu {
          Button(localized("Message"), systemImage: "message") {
            Task { await search.tap(person) }
          }
          Button(localized("Voice call"), systemImage: "phone") {
            Task { await search.call(person, isVoice: true, with: caller) }
          }
          Button(localized("Video call"), systemImage: "video") {
            Task { await search.call(person, isVoice: false, with: caller) }
          }
        } label: {
          Image(systemName: "ellipsis.circle")
            .imageScale(.large)
            .foregroundStyle(SysColors.primary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(search.isCreating)
        .accessibilityLabel(localized("Actions for \(person.name)"))
      }
    } else {
      content
    }
  }
}
