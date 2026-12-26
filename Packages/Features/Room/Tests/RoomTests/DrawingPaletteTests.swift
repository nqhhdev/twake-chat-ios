import PencilKit
import SwiftUI
import Testing
import UIKit

@testable import Room

@MainActor
struct DrawingPaletteTests {
  private final class Palette: ToolPalette {
    var colorUserInterfaceStyle = UIUserInterfaceStyle.unspecified
    var isVisible: Bool?
    var observers: [ObjectIdentifier] = []

    func setVisible(_ visible: Bool, forFirstResponder responder: UIResponder) {
      isVisible = visible
    }

    func addObserver(_ observer: any PKToolPickerObserver) {
      observers.append(ObjectIdentifier(observer))
    }

    func removeObserver(_ observer: any PKToolPickerObserver) {
      observers.removeAll { $0 == ObjectIdentifier(observer) }
    }
  }

  @Test func dismantlingHidesThePaletteAndRemovesTheObserver() {
    let palette = Palette()
    let coordinator = DrawingCanvas.Coordinator(
      drawing: .constant(PKDrawing()), picker: palette)
    let canvas = PaletteCanvasView()
    coordinator.attach(canvas)
    #expect(palette.observers == [ObjectIdentifier(canvas)])

    DrawingCanvas.dismantleUIView(canvas, coordinator: coordinator)

    #expect(palette.isVisible == false)
    #expect(palette.observers.isEmpty)
    #expect(canvas.onWindowChange == nil)
  }

  @Test func thePaletteIsNotShownForACanvasThatIsGone() {
    let palette = Palette()
    let coordinator = DrawingCanvas.Coordinator(
      drawing: .constant(PKDrawing()), picker: palette)
    let canvas = PaletteCanvasView()
    coordinator.attach(canvas)

    coordinator.show(on: canvas)
    #expect(palette.isVisible == nil)

    DrawingCanvas.dismantleUIView(canvas, coordinator: coordinator)
    coordinator.show(on: canvas)
    #expect(palette.isVisible == false)
  }
}
