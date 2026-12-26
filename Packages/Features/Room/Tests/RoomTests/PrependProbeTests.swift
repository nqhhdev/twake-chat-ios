import SwiftUI
import Testing
import UIKit

@testable import Room

private enum Variant: String, CaseIterable {
  case asNow, early, earlyReset, noTargets, noPosition, adjustmentOff, bottomPosition, observed
}

@Observable @MainActor
private final class ProbeModel {
  var rows = (0..<30).map { "\($0)" }
  var prepending = false
  @ObservationIgnored var frames: [String: CGRect] = [:]
}

private struct ProbeView: View {
  let model: ProbeModel
  let variant: Variant
  @State private var position = ScrollPosition(idType: String.self)

  var body: some View {
    Group {
      if variant == .noPosition {
        list
      } else {
        list.scrollPosition(
          $position,
          anchor: variant == .bottomPosition && model.prepending ? .bottom : RoomMetrics.topAnchor
        )
      }
    }
    .onAppear { position.scrollTo(id: "1", anchor: .top) }
    .onChange(of: model.prepending) {
      if variant == .earlyReset { position = ScrollPosition(idType: String.self) }
    }
  }

  private var list: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(model.rows, id: \.self) { row in
          VStack(spacing: 0) {
            if row == model.rows.first { Color.clear.frame(height: 12) }
            Text(row).frame(maxWidth: .infinity, minHeight: 66, maxHeight: 66)
          }
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .scrollView)
          } action: {
            model.frames[row] = $0
          }
        }
      }
      .scrollTargetLayout(isEnabled: !(variant == .noTargets && model.prepending))
    }
    .defaultScrollAnchor(model.prepending ? .bottom : nil, for: .sizeChanges)
  }
}

@MainActor
@Suite(.serialized)
struct PrependProbeTests {
  private func scrollView(in view: UIView) -> UIScrollView? {
    if let found = view as? UIScrollView { return found }
    return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
  }

  private func pause() async throws {
    try await Task.sleep(for: .milliseconds(700))
  }

  @Test(.timeLimit(.minutes(3))) func measuresWhatAPrependDoes() async throws {
    for variant in Variant.allCases {
      for cut in [CGFloat(0), 20] {
        let model = ProbeModel()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 800))
        let screen = UIHostingController(rootView: ProbeView(model: model, variant: variant))
        window.rootViewController = screen
        window.isHidden = false
        try await pause()
        let scroll = try #require(scrollView(in: screen.view))
        let first = try #require(model.frames["1"]).minY
        scroll.setContentOffset(
          CGPoint(x: 0, y: scroll.contentOffset.y + first + cut), animated: false)
        try await pause()
        let before = model.frames["2"]?.minY ?? -999
        var observation: NSKeyValueObservation?
        if variant == .observed {
          let distance = scroll.contentSize.height - scroll.contentOffset.y
          observation = scroll.observe(\.contentSize) { scroll, _ in
            MainActor.assumeIsolated {
              scroll.bounds.origin.y = scroll.contentSize.height - distance
            }
          }
        }
        let older = (1...20).map { "o\($0)" } + model.rows
        if variant == .early || variant == .earlyReset {
          model.prepending = true
          try await pause()
          model.rows = older
        } else if variant == .adjustmentOff {
          withTransaction(\.scrollContentOffsetAdjustmentBehavior, .disabled) {
            model.prepending = true
            model.rows = older
          }
        } else if variant == .observed {
          model.rows = older
        } else {
          model.prepending = true
          model.rows = older
        }
        try await pause()
        let after = model.frames["2"]?.minY ?? -999
        print("PROBE \(variant.rawValue) cut=\(cut) before=\(before) after=\(after)")
        observation?.invalidate()
        window.isHidden = true
      }
    }
  }
}
