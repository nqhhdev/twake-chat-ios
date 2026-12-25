import CoreLocation
import DesignSystem
import Domain
import MapKit
import SwiftUI
import UIKit

struct ShareLocationSheet: View {
  let viewModel: RoomViewModel

  @State private var model = LocationShareModel(locator: SystemLocator())
  @State private var camera: MapCameraPosition
  @State private var center: CLLocationCoordinate2D
  @State private var followsNextFix = true
  @State private var height: CGFloat = 0
  @State private var controlsHeight: CGFloat = 0
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase

  init(viewModel: RoomViewModel) {
    self.viewModel = viewModel
    let opening = LocationShareModel.openingCenter(
      secondsFromGMT: TimeZone.current.secondsFromGMT())
    let center = CLLocationCoordinate2D(latitude: opening.latitude, longitude: opening.longitude)
    _center = State(initialValue: center)
    _camera = State(
      initialValue: .region(
        MKCoordinateRegion(
          center: center, span: MKCoordinateSpan(latitudeDelta: 90, longitudeDelta: 90))))
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        map
        ScrollView {
          controls.onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            controlsHeight = $0
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(controlsHeight, height / 2))
        .background(.bar)
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        height = $0
      }
      .navigationTitle(localized("Location"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(localized("Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) {
          Button(localized("Show my position"), systemImage: "location") {
            followsNextFix = true
            model.locate()
            centerOnFix()
          }
          .disabled(!model.canAskOwnPosition)
        }
      }
    }
    .onAppear { model.start() }
    .onDisappear { model.stop() }
    .task(id: model.access) { await model.checkSystemLocation() }
    .task(id: model.fix?.date) {
      guard let lifetime = model.remainingFixLifetime else { return }
      try? await Task.sleep(for: .seconds(lifetime))
      if !Task.isCancelled { model.dropStaleFix() }
    }
    .onChange(of: scenePhase) {
      switch scenePhase {
      case .background:
        model.leave()
      case .active:
        model.comeBack()
        Task { await model.checkSystemLocation() }
      default:
        break
      }
    }
    .onChange(of: model.fix) {
      if followsNextFix { centerOnFix() }
    }
  }

  private var map: some View {
    MapReader { proxy in
      Map(position: $camera) {
        if let fix = model.fix {
          Marker(
            localized("My position"), systemImage: "location.fill",
            coordinate: coordinate(fix.point)
          )
          .tint(.blue)
        }
        if let pin = model.pin {
          Marker(localized("Dropped pin"), coordinate: coordinate(pin))
        }
      }
      .onMapCameraChange { center = $0.region.center }
      .onTapGesture { position in
        if let tapped = proxy.convert(position, from: .local) { drop(tapped) }
      }
    }
  }

  private var controls: some View {
    VStack(spacing: 8) {
      note
      Button {
        if let location = model.shareOwnPosition() {
          send(location)
        } else {
          followsNextFix = true
          model.locate()
        }
      } label: {
        HStack(spacing: 8) {
          if model.isLocating { ProgressView() }
          Text(localized("Share my location"))
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .disabled(!model.canAskOwnPosition || model.isLocating || model.hasShared)
      Button {
        drop(center)
      } label: {
        Text(localized("Drop a pin in the middle of the map"))
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
      Button {
        if let location = model.sharePin() { send(location) }
      } label: {
        Text(localized("Share this place"))
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
      .disabled(model.pin == nil || model.hasShared)
    }
    .controlSize(.large)
    .padding()
  }

  @ViewBuilder private var note: some View {
    if model.isSystemLocationOff {
      Text(
        localized(
          "Location Services are off on this device. Turn them on in Settings, Privacy & Security, or share a pin."
        )
      )
      .textStyle(TextStyles.bodySmall)
      .multilineTextAlignment(.center)
    } else if model.access == .denied {
      Text(localized("Location access is off. Tap the map to share a place."))
        .textStyle(TextStyles.bodySmall)
        .multilineTextAlignment(.center)
      Button(localized("Open Settings")) {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
      }
    } else {
      if model.hasFailed {
        Text(localized("Your position could not be found."))
          .textStyle(TextStyles.bodySmall)
      } else if model.isApproximate {
        Text(localized("Approximate location: your position may be several kilometres off."))
          .textStyle(TextStyles.bodySmall)
          .multilineTextAlignment(.center)
      }
      if model.pin == nil {
        Text(localized("Tap the map to drop a pin."))
          .textStyle(TextStyles.bodySmall)
          .foregroundStyle(SurfaceColors.secondaryText)
      }
    }
  }

  private func coordinate(_ point: GeoPoint) -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
  }

  private func drop(_ place: CLLocationCoordinate2D) {
    followsNextFix = false
    model.pin = GeoPoint(latitude: place.latitude, longitude: place.longitude)
  }

  private func centerOnFix() {
    guard let fix = model.fix else { return }
    followsNextFix = false
    camera = .region(
      MKCoordinateRegion(
        center: coordinate(fix.point), latitudinalMeters: 800, longitudinalMeters: 800))
  }

  private func send(_ location: LocationShare) {
    dismiss()
    Task { await viewModel.send(location: location) }
  }
}
