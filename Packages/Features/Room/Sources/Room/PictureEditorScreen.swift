import AVFoundation
import DesignSystem
import PencilKit
import SwiftUI

struct PictureEditorScreen: View {
  let item: AttachmentLoader.Loaded
  let account: URL
  let onSave: (AttachmentLoader.Loaded) -> Void

  private enum Tool {
    case crop, draw, text, hide
  }

  private enum Ratio: CaseIterable, Identifiable {
    case free, original, square, fourByThree, threeByFour, wide, tall

    var id: Self { self }

    var title: String {
      switch self {
      case .free: localized("Free")
      case .original: localized("Original")
      case .square: localized("Square")
      case .fourByThree: "4:3"
      case .threeByFour: "3:4"
      case .wide: "16:9"
      case .tall: "9:16"
      }
    }

    func aspect(of size: CGSize) -> CGFloat? {
      switch self {
      case .free: nil
      case .original: size.height > 0 ? size.width / size.height : nil
      case .square: 1
      case .fourByThree: 4 / 3
      case .threeByFour: 3 / 4
      case .wide: 16 / 9
      case .tall: 9 / 16
      }
    }
  }

  private struct Rendered {
    let image: CGImage
    let steps: Int
  }

  @State private var steps: [PictureEdit.Step] = []
  @State private var base: CGImage?
  @State private var rendered: Rendered?
  @State private var tool: Tool?
  @State private var stepsBeforeTool = 0
  @State private var ratio = Ratio.free
  @State private var cropRect = PictureEdit.full
  @State private var dragStart: CGRect?
  @State private var hiding: CGRect?
  @State private var drawing = PKDrawing()
  @State private var canvasSize = CGSize.zero
  @State private var text = ""
  @State private var typed = ""
  @State private var textCentre = CGPoint(x: 0.5, y: 0.5)
  @State private var textScale: CGFloat = 1
  @State private var isAskingText = false
  @State private var isSaving = false
  @State private var hasFailed = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.displayScale) private var displayScale

  private var isBusy: Bool { isSaving || rendered?.steps != steps.count }

  private var imageSize: CGSize {
    rendered.map { CGSize(width: $0.image.width, height: $0.image.height) } ?? .zero
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 12) {
        canvas
          .padding(.horizontal, 24)
          .padding(.top, 12)
          .padding(.bottom, tool == .draw ? 100 : 0)
        if tool == .crop { ratioBar }
        if tool != .draw { toolBar }
      }
      .background(SysColors.background)
      .navigationTitle(localized("Edit picture"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { bar }
      .overlay { if isSaving { ProgressView().controlSize(.large) } }
    }
    .interactiveDismissDisabled()
    .task {
      let file = item.fileURL
      base = await Self.decode(file)
      if let base {
        rendered = Rendered(image: base, steps: 0)
      } else {
        hasFailed = true
      }
    }
    .task(id: steps.count) {
      guard let base else { return }
      let wanted = steps
      let image = await Self.render(wanted, on: base)
      guard !Task.isCancelled else { return }
      if let image {
        rendered = Rendered(image: image, steps: wanted.count)
      } else {
        steps.removeLast()
        hasFailed = true
      }
    }
    .alert(localized("Add Text"), isPresented: $isAskingText) {
      TextField(localized("Text"), text: $typed)
      Button(localized("Cancel"), role: .cancel) {}
      Button(localized("Add")) {
        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        start(.text)
        text = typed
        textCentre = CGPoint(x: 0.5, y: 0.5)
        textScale = 1
      }
    }
    .alert(localized("This picture could not be edited."), isPresented: $hasFailed) {
      if base == nil {
        Button(localized("Cancel"), role: .cancel) { dismiss() }
      } else {
        Button(localized("Keep editing"), role: .cancel) {}
        Button(localized("Discard changes"), role: .destructive) { dismiss() }
      }
    }
  }

  @ImageDecodeWork
  private static func decode(_ file: URL) -> CGImage? {
    PictureEdit.decode(file, maxPixels: PictureEdit.previewPixels)
  }

  @ImageDecodeWork
  private static func render(_ steps: [PictureEdit.Step], on base: CGImage) -> CGImage? {
    PictureEdit.apply(steps, to: base)
  }

  @ToolbarContentBuilder
  private var bar: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button(localized("Cancel")) {
        if tool == nil {
          dismiss()
        } else {
          steps.removeLast(max(0, steps.count - stepsBeforeTool))
          tool = nil
        }
      }
      .disabled(isSaving)
    }
    if tool == .draw {
      ToolbarItem(placement: .topBarTrailing) {
        Button(localized("Undo"), systemImage: "arrow.uturn.backward") {
          if !drawing.strokes.isEmpty { drawing.strokes.removeLast() }
        }
        .disabled(drawing.strokes.isEmpty)
      }
    }
    ToolbarItem(placement: .confirmationAction) {
      if tool == nil {
        Button(localized("Done"), action: save)
          .disabled(isBusy)
      } else {
        Button(localized("Apply"), action: applyTool)
      }
    }
  }

  private var canvas: some View {
    GeometryReader { proxy in
      if let rendered {
        let frame = AVMakeRect(
          aspectRatio: imageSize, insideRect: CGRect(origin: .zero, size: proxy.size))
        ZStack(alignment: .topLeading) {
          Image(decorative: rendered.image, scale: 1)
            .resizable()
            .accessibilityElement()
            .accessibilityLabel(localized("Picture"))
          overlay(in: frame.size)
        }
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX, y: frame.midY)
        .onChange(of: frame.size, initial: true) { old, new in
          if old.width > 0, old != new, !drawing.strokes.isEmpty {
            let scale = new.width / old.width
            drawing = drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
          }
          canvasSize = new
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  @ViewBuilder
  private func overlay(in size: CGSize) -> some View {
    switch tool {
    case .crop: cropOverlay(in: size)
    case .hide: hideOverlay(in: size)
    case .draw:
      DrawingCanvas(drawing: $drawing)
        .accessibilityLabel(localized("Drawing area"))
    case .text: textOverlay(in: size)
    case nil: EmptyView()
    }
  }

  private func scaled(_ rect: CGRect, to size: CGSize) -> CGRect {
    rect.applying(CGAffineTransform(scaleX: size.width, y: size.height))
  }

  private func cropOverlay(in size: CGSize) -> some View {
    let box = scaled(cropRect, to: size)
    return ZStack(alignment: .topLeading) {
      Path { path in
        path.addRect(CGRect(origin: .zero, size: size))
        path.addRect(box)
      }
      .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
      .allowsHitTesting(false)
      Rectangle()
        .fill(.white.opacity(0.001))
        .border(.white, width: 2)
        .frame(width: box.width, height: box.height)
        .offset(x: box.minX, y: box.minY)
        .gesture(cropDrag(in: size) { start, delta in PictureEdit.moved(start, by: delta) })
        .accessibilityLabel(localized("Crop area"))
      ForEach(PictureEdit.Corner.allCases, id: \.self) { corner in
        handle(corner, box: box, size: size)
      }
    }
  }

  private func handle(_ corner: PictureEdit.Corner, box: CGRect, size: CGSize) -> some View {
    let isLeft = corner == .topLeft || corner == .bottomLeft
    let isTop = corner == .topLeft || corner == .topRight
    let aspect = ratio.aspect(of: imageSize)
    return Circle()
      .fill(.white)
      .overlay { Circle().stroke(.black.opacity(0.4)) }
      .frame(width: 22, height: 22)
      .frame(width: 44, height: 44)
      .contentShape(Rectangle())
      .position(x: isLeft ? box.minX : box.maxX, y: isTop ? box.minY : box.maxY)
      .gesture(
        cropDrag(in: size) { start, delta in
          PictureEdit.resized(
            start, corner: corner, by: delta, aspect: aspect, in: imageSize)
        }
      )
      .accessibilityElement()
      .accessibilityLabel(cornerName(corner))
      .accessibilityAdjustableAction { direction in
        let step: CGFloat = direction == .increment ? 0.05 : -0.05
        cropRect = PictureEdit.resized(
          cropRect, corner: corner,
          by: CGSize(width: isLeft ? -step : step, height: isTop ? -step : step),
          aspect: aspect, in: imageSize)
      }
  }

  private func cornerName(_ corner: PictureEdit.Corner) -> String {
    switch corner {
    case .topLeft: localized("Top left corner")
    case .topRight: localized("Top right corner")
    case .bottomLeft: localized("Bottom left corner")
    case .bottomRight: localized("Bottom right corner")
    }
  }

  private func cropDrag(
    in size: CGSize, _ change: @escaping (CGRect, CGSize) -> CGRect
  ) -> some Gesture {
    DragGesture(coordinateSpace: .global)
      .onChanged { value in
        let start = dragStart ?? cropRect
        dragStart = start
        cropRect = change(
          start,
          CGSize(
            width: value.translation.width / size.width,
            height: value.translation.height / size.height))
      }
      .onEnded { _ in dragStart = nil }
  }

  private func hideOverlay(in size: CGSize) -> some View {
    ZStack(alignment: .topLeading) {
      Color.white.opacity(0.001)
      if let hiding {
        let box = scaled(hiding, to: size)
        Rectangle()
          .fill(.black)
          .frame(width: box.width, height: box.height)
          .offset(x: box.minX, y: box.minY)
      }
    }
    .gesture(
      DragGesture(minimumDistance: 4)
        .onChanged { value in hiding = area(from: value, in: size) }
        .onEnded { value in
          let drawn = area(from: value, in: size)
          hiding = nil
          if !drawn.isEmpty { steps.append(.hide(drawn)) }
        }
    )
    .accessibilityElement()
    .accessibilityLabel(localized("Drag over what to hide"))
    .accessibilityValue(hiding.map(areaValue) ?? "")
    .accessibilityActions {
      moveActions { delta in hiding = PictureEdit.moved(hiding ?? Self.middle, by: delta) }
      Button(localized("Larger")) {
        hiding = PictureEdit.resized(hiding ?? Self.middle, by: 1.25)
      }
      Button(localized("Smaller")) {
        hiding = PictureEdit.resized(hiding ?? Self.middle, by: 0.8)
      }
      Button(localized("Cover this area")) {
        steps.append(.hide(hiding ?? Self.middle))
        hiding = nil
      }
    }
  }

  private static let middle = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)

  private func areaValue(_ area: CGRect) -> String {
    let left = Int((area.minX * 100).rounded())
    let top = Int((area.minY * 100).rounded())
    let width = Int((area.width * 100).rounded())
    let height = Int((area.height * 100).rounded())
    return localized(
      "Left \(left) percent, top \(top) percent, width \(width) percent, height \(height) percent")
  }

  @ViewBuilder
  private func moveActions(_ move: @escaping (CGSize) -> Void) -> some View {
    Button(localized("Move up")) { move(CGSize(width: 0, height: -0.05)) }
    Button(localized("Move down")) { move(CGSize(width: 0, height: 0.05)) }
    Button(localized("Move left")) { move(CGSize(width: -0.05, height: 0)) }
    Button(localized("Move right")) { move(CGSize(width: 0.05, height: 0)) }
  }

  private func moveText(by delta: CGSize) {
    textCentre = CGPoint(
      x: min(max(textCentre.x + delta.width, 0), 1),
      y: min(max(textCentre.y + delta.height, 0), 1))
  }

  private func area(from value: DragGesture.Value, in size: CGSize) -> CGRect {
    CGRect(
      x: value.startLocation.x / size.width, y: value.startLocation.y / size.height,
      width: value.translation.width / size.width, height: value.translation.height / size.height
    )
    .standardized
    .intersection(PictureEdit.full)
  }

  private func textOverlay(in size: CGSize) -> some View {
    let layout = PictureEdit.textLayout(text, in: size, centre: textCentre, scale: textScale)
    let plate = layout.plate.applying(CGAffineTransform(scaleX: layout.unit, y: layout.unit))
    return Image(uiImage: PictureEdit.textImage(layout, pixelsPerUnit: layout.unit * displayScale))
      .resizable()
      .frame(width: plate.width, height: plate.height)
      .position(x: plate.midX, y: plate.midY)
      .gesture(
        DragGesture(coordinateSpace: .named("picture"))
          .onChanged { value in
            textCentre = CGPoint(
              x: min(max(value.location.x / size.width, 0), 1),
              y: min(max(value.location.y / size.height, 0), 1))
          }
      )
      .frame(width: size.width, height: size.height)
      .coordinateSpace(.named("picture"))
      .accessibilityElement()
      .accessibilityLabel(text)
      .accessibilityActions {
        moveActions(moveText)
        Button(localized("Larger")) { textScale = min(textScale * 1.25, 4) }
        Button(localized("Smaller")) { textScale = max(textScale * 0.8, 0.5) }
      }
  }

  private var ratioBar: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(Ratio.allCases) { one in
          Button(one.title) {
            ratio = one
            cropRect =
              one.aspect(of: imageSize).map {
                PictureEdit.centredCrop(aspect: $0, in: imageSize)
              } ?? PictureEdit.full
          }
          .buttonStyle(.bordered)
          .tint(ratio == one ? SysColors.primary : SysColors.textSecondary)
          .accessibilityAddTraits(ratio == one ? .isSelected : [])
        }
      }
      .padding(.horizontal, 16)
    }
    .scrollIndicators(.hidden)
    .disabled(isBusy)
  }

  private var toolBar: some View {
    ViewThatFits(in: .horizontal) {
      tools
      ScrollView(.horizontal) { tools }
        .scrollIndicators(.hidden)
    }
    .padding(.bottom, 8)
    .disabled(isBusy)
  }

  private var tools: some View {
    HStack(spacing: 4) {
      toolButton(localized("Crop"), "crop", isOn: tool == .crop) { start(.crop) }
      toolButton(localized("Rotate"), "rotate.right", isOn: false) { steps.append(.rotate) }
        .disabled(tool != nil)
      toolButton(localized("Draw"), "pencil.tip", isOn: false) { start(.draw) }
      toolButton(localized("Text"), "textformat", isOn: tool == .text) {
        typed = ""
        isAskingText = true
      }
      toolButton(localized("Hide"), "eye.slash", isOn: tool == .hide) { start(.hide) }
      toolButton(localized("Undo"), "arrow.uturn.backward", isOn: false) {
        steps.removeLast()
      }
      .disabled(steps.isEmpty || (tool != nil && steps.count <= stepsBeforeTool))
    }
    .padding(.horizontal, 16)
  }

  private func toolButton(
    _ title: String, _ symbol: String, isOn: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(spacing: 4) {
        Image(systemName: symbol).font(.title3)
        Text(verbatim: title).font(.caption).lineLimit(1)
      }
      .frame(minWidth: 52, minHeight: 44)
      .foregroundStyle(isOn ? SysColors.primary : SysColors.textSecondary)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }

  private func start(_ next: Tool) {
    if tool != nil { applyTool() }
    stepsBeforeTool = steps.count
    ratio = .free
    cropRect = PictureEdit.full
    drawing = PKDrawing()
    hiding = nil
    tool = next
  }

  private func applyTool() {
    switch tool {
    case .crop:
      if cropRect != PictureEdit.full { steps.append(.crop(cropRect)) }
    case .draw:
      if !drawing.strokes.isEmpty { steps.append(.draw(drawing, canvas: canvasSize)) }
    case .text:
      steps.append(.text(text, centre: textCentre, scale: textScale))
    case .hide:
      if let hiding { steps.append(.hide(hiding)) }
      hiding = nil
    case nil:
      break
    }
    tool = nil
  }

  private func save() {
    guard !steps.isEmpty else { return dismiss() }
    isSaving = true
    let wanted = steps
    Task {
      do {
        onSave(try await item.edited(wanted, in: account))
        dismiss()
      } catch {
        isSaving = false
        hasFailed = true
      }
    }
  }
}

@MainActor
protocol ToolPalette: AnyObject {
  var colorUserInterfaceStyle: UIUserInterfaceStyle { get set }
  func setVisible(_ visible: Bool, forFirstResponder responder: UIResponder)
  func addObserver(_ observer: any PKToolPickerObserver)
  func removeObserver(_ observer: any PKToolPickerObserver)
}

extension PKToolPicker: ToolPalette {}

final class PaletteCanvasView: PKCanvasView {
  var onWindowChange: ((_ isInWindow: Bool) -> Void)?

  override func willMove(toWindow newWindow: UIWindow?) {
    super.willMove(toWindow: newWindow)
    if newWindow == nil { onWindowChange?(false) }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil { onWindowChange?(true) }
  }
}

struct DrawingCanvas: UIViewRepresentable {
  @Binding var drawing: PKDrawing

  func makeUIView(context: Context) -> PaletteCanvasView {
    let canvas = PaletteCanvasView()
    canvas.backgroundColor = .clear
    canvas.isOpaque = false
    canvas.drawingPolicy = .anyInput
    canvas.isScrollEnabled = false
    canvas.overrideUserInterfaceStyle = .light
    canvas.delegate = context.coordinator
    context.coordinator.attach(canvas)
    return canvas
  }

  func updateUIView(_ canvas: PaletteCanvasView, context: Context) {
    context.coordinator.drawing = $drawing
    if canvas.drawing != drawing { canvas.drawing = drawing }
  }

  static func dismantleUIView(_ canvas: PaletteCanvasView, coordinator: Coordinator) {
    coordinator.detach(canvas)
  }

  func makeCoordinator() -> Coordinator { Coordinator(drawing: $drawing) }

  final class Coordinator: NSObject, PKCanvasViewDelegate {
    var drawing: Binding<PKDrawing>
    private let picker: any ToolPalette
    private var isDetached = false

    init(drawing: Binding<PKDrawing>, picker: any ToolPalette = PKToolPicker()) {
      self.drawing = drawing
      self.picker = picker
    }

    func attach(_ canvas: PaletteCanvasView) {
      picker.colorUserInterfaceStyle = .light
      picker.addObserver(canvas)
      canvas.onWindowChange = { [weak self, weak canvas] isInWindow in
        guard let self, let canvas else { return }
        if isInWindow {
          Task { self.show(on: canvas) }
        } else {
          hide(from: canvas)
        }
      }
    }

    func show(on canvas: PaletteCanvasView) {
      guard !isDetached, canvas.window != nil else { return }
      picker.setVisible(true, forFirstResponder: canvas)
      canvas.becomeFirstResponder()
    }

    func detach(_ canvas: PaletteCanvasView) {
      isDetached = true
      canvas.onWindowChange = nil
      hide(from: canvas)
      picker.removeObserver(canvas)
    }

    private func hide(from canvas: PaletteCanvasView) {
      picker.setVisible(false, forFirstResponder: canvas)
      canvas.resignFirstResponder()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
      drawing.wrappedValue = canvasView.drawing
    }
  }
}
