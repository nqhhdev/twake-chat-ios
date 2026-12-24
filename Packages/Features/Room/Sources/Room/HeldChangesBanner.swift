import DesignSystem
import SwiftUI

struct HeldChangesBanner: View {
  let send: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(
        localized(
          "A vote or another change you made before leaving this chat was not sent. New messages wait until you send it."
        )
      )
      .textStyle(TextStyles.bodySmall)
      .foregroundStyle(SysColors.textSecondary)
      Button(localized("Send it now"), action: send)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .background(SysColors.secondaryContainer)
  }
}
