import SwiftUI

#if os(iOS)
  public struct SceneCaptureReader: UIViewRepresentable {
    @Binding var isCaptured: Bool

    public init(isCaptured: Binding<Bool>) {
      _isCaptured = isCaptured
    }

    public func makeUIView(context: Context) -> CaptureProbe {
      let view = CaptureProbe()
      view.onChange = { isCaptured = $0 }
      return view
    }

    public func updateUIView(_ uiView: CaptureProbe, context: Context) {
      uiView.onChange = { isCaptured = $0 }
    }
  }

  public final class CaptureProbe: UIView {
    var onChange: (Bool) -> Void = { _ in }

    public override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      backgroundColor = .clear
      registerForTraitChanges([UITraitSceneCaptureState.self]) { (view: CaptureProbe, _) in
        view.report()
      }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { nil }

    public override func didMoveToWindow() {
      super.didMoveToWindow()
      report()
    }

    func report() {
      onChange(traitCollection.sceneCaptureState != .inactive)
    }
  }
#else
  public struct SceneCaptureReader: View {
    @Binding var isCaptured: Bool

    public init(isCaptured: Binding<Bool>) {
      _isCaptured = isCaptured
    }

    public var body: some View { Color.clear.frame(width: 0, height: 0) }
  }
#endif
