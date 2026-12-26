import Settings
import SwiftUI
import UIKit

extension Notification.Name {
  static let deviceShaken = Notification.Name("app.twake.ios.chat.deviceShaken")
}

extension UIWindow {
  override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
    super.motionEnded(motion, with: event)
    if motion == .motionShake {
      NotificationCenter.default.post(name: .deviceShaken, object: nil)
    }
  }
}

struct ShakeToReport: ViewModifier {
  @AppStorage(ProblemReportDefaults.shakeKey) private var isEnabled = false
  @State private var report: ReportProblemViewModel?

  func body(content: Content) -> some View {
    content
      .onReceive(NotificationCenter.default.publisher(for: .deviceShaken)) { _ in
        guard isEnabled, report == nil, let service = ProblemReportService.inAppGroup() else {
          return
        }
        report = ReportProblemViewModel(reporter: service)
      }
      .sheet(item: $report) { ReportProblemScreen(viewModel: $0) }
  }
}
